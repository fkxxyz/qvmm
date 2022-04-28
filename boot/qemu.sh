
boot_modules=(
  virtio_pci
    virtio_ring
    virtio
  virtio_blk
  sd_mod
    scsi_mod
    t10-pi
      crc-t10dif
        crct10dif_common
  ahci
    libahci
    libata
      scsi_mod
  ext4
    mbcache
    jbd2
    crc16
  vfat
  9pnet_virtio
  9p
    9pnet
  crc32c_generic
)

boot_init='#!/usr/bin/busybox ash
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

echo "mounting /dev /sys /proc ..."
mount -t devtmpfs devtmpfs /dev -o nosuid,mode=0755
mount -t sysfs sysfs /sys -o nosuid,noexec,nodev
mount -t proc proc /proc -o nosuid,noexec,nodev

[ -c /dev/null ] || mknod -m 666 /dev/null c 1 3
[ -c /dev/kmsg ] || mknod -m 660 /dev/kmsg c 1 11
[ -c /dev/ptmx ] || mknod -m 666 /dev/ptmx c 5 2

[ -d /dev/pts ] || mkdir -m 755 /dev/pts
mount -t devpts -o gid=5,mode=0620,noexec,nosuid devpts /dev/pts

[ -d /dev/shm ] || mkdir /dev/shm
mount -t tmpfs -o nodev,nosuid,noexec shm /dev/shm

set -- $(cat /proc/cmdline)

echo "loading modules ..."

# block & filesystem
modprobe virtio_pci
modprobe virtio_blk
modprobe ahci
modprobe sd_mod
modprobe ext4
modprobe vfat
modprobe crc32c_generic
modprobe 9pnet_virtio
modprobe 9p

# keyboard
#modprobe atkbd
#modprobe libps2
#modprobe i8042

echo "prepare switch_root ..."
mkdir -p /new_root
root="$(sed -nE "/\\broot=([^[:space:]]*)\\b/{s/.*\\broot=([^[:space:]]*)\\b.*/\\1/g;p}" /proc/cmdline)"
if [ ! "$root" ]; then
  root="/dev/vda1"
fi
while ! mount "$root" /new_root; do
  echo "Error: mount failed: $root" >&2
  ash
done

echo -n "prepare /lib/modules ..."
lib_modules="$(sed -nE "/\\blib_modules=([^[:space:]]*)\\b/{s/.*\\broot=([^[:space:]]*)\\b.*/\\1/g;p}" /proc/cmdline)"
if [ "$lib_modules" ]; then
  mkdir -p /new_root/lib/modules
  while ! mount -t ext4 "$lib_modules" /new_root/lib/modules; do
    echo "Error: mount failed: $lib_modules" >&2
    ash
  done
else
  echo " skip."
fi

echo "prepare hostname ..."
if grep -Eq "(^|.*[[:space:]])systemd\\.hostname=" "/proc/cmdline"; then
  mkdir -p /new_root/etc
  sed -nE "s/(^|.*[[:space:]])systemd\\.hostname=([^[:space:]]*).*/\\2/;p" "/proc/cmdline" > "/new_root/etc/hostname"
  hostname -F "/new_root/etc/hostname"
fi

echo "prepare init ..."
while [ ! -x /new_root/sbin/init ] && [ ! -h /new_root/sbin/init ]; do
  echo "Error: no init" >&2
  ash
done

mkdir -p /new_root/sys /new_root/proc /new_root/dev
mount -o bind /sys /new_root/sys
mount -o bind /proc /new_root/proc
mount -o bind /dev /new_root/dev
mount -o bind /dev/pts /new_root/dev/pts

echo "switch_root ..."
exec switch_root /new_root /sbin/init
'

