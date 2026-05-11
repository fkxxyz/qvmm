
boot_modules=(
  sd_mod
  scsi_mod
  ahci
  ext4
  vfat
  nls_cp437
  nls_ascii
  crc32c_generic
  usb_storage
  ehci_hcd
  uhci_hcd
  ata_generic
  ata_piix

  virtio_pci
  virtio_blk
  virtio_net
  9pnet_virtio
  9p

  squashfs
  overlay
  cdrom
  sr_mod
  isofs
  loop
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
modprobe sd_mod
modprobe scsi_mod
modprobe ahci
modprobe ext4
modprobe vfat
modprobe nls_cp437
modprobe nls_ascii
modprobe crc32c_generic
modprobe usb_storage
modprobe ehci_hcd
modprobe uhci_hcd
modprobe ata_generic
modprobe ata_piix

modprobe virtio_pci
modprobe virtio_blk
modprobe virtio_net
modprobe 9pnet_virtio
modprobe 9p

modprobe squashfs
modprobe overlay
modprobe cdrom
modprobe sr_mod
modprobe isofs
modprobe loop

# keyboard
#modprobe atkbd
#modprobe libps2
#modprobe i8042

echo "prepare switch_root ..."
mkdir -p /new_root
root="$(sed -nE "/\\broot=([^[:space:]]*)/{s/.*\\broot=([^[:space:]]*).*/\\1/g;p}" /proc/cmdline)"
if [ ! "$root" ]; then
  root="/dev/vda1"
fi
while ! mount "$root" /new_root; do
  echo "Error: mount failed: $root" >&2
  ash
done

echo -n "prepare /lib/modules ..."
lib_modules="$(sed -nE "/\\blib_modules=([^[:space:]]*)/{s/.*\\blib_modules=([^[:space:]]*).*/\\1/g;p}" /proc/cmdline)"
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

