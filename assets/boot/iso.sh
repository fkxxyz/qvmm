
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

echo "prepare /run/iso_boot/iso_root ..."
mkdir -p /run/iso_boot/iso_root
iso_root="$(sed -nE "/\\biso_root=([^[:space:]]*)/{s/.*\\biso_root=([^[:space:]]*).*/\\1/g;p}" /proc/cmdline)"
if [ ! "$iso_root" ]; then
  echo "Error: no iso_root" >&2
  ash
fi
if [ "${iso_root:0:6}" == "LABEL=" ]; then
  label="${iso_root:6}"
  iso_root="$(blkid | sed -nE '"'"'/LABEL="'"'"'"$label"'"'"'"/{s/^([^:]+):.*/\1/g;p}'"'"' | sort | head -1)"
fi
if ! mount "$iso_root" /run/iso_boot/iso_root; then
  echo "Error: mount failed: $iso_root" >&2
  ash
fi

echo "prepare /run/iso_boot/root.img ..."
root_img="$(sed -nE "/\\broot_img=([^[:space:]]*)/{s/.*\\broot_img=([^[:space:]]*).*/\\1/g;p}" /proc/cmdline)"
if [ ! "$root_img" ]; then
  echo "Error: no root_img" >&2
  ash
fi
if ! cp "/run/iso_boot/iso_root/$root_img" /run/iso_boot/root.img; then
  echo "Error: copy to tmpfs failed: /run/iso_boot/iso_root/$root_img" >&2
  ash
fi

echo "prepare /run/iso_boot/rootfs ..."
mkdir -p /run/iso_boot/rootfs
while ! mount /run/iso_boot/root.img /run/iso_boot/rootfs; do
  echo "Error: mount failed: /run/iso_boot/root.img" >&2
  ash
done

echo "prepare /new_root ..."
mkdir -p /new_root
mkdir -p /run/iso_boot/overlay_work
mkdir -p /run/iso_boot/rootfs_overlay
if ! mount -t overlay overlay -o lowerdir=/run/iso_boot/rootfs,upperdir=/run/iso_boot/rootfs_overlay,workdir=/run/iso_boot/overlay_work /new_root; then
  echo "Error: mount overlay failed." >&2
  ash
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
mount -o bind /run /new_root/run

echo "switch_root ..."
exec switch_root /new_root /sbin/init
'

