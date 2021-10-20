#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"

print_grub_menuentry(){
  # $1 分区表类型 (dos/gpt)
  # $2 boot uuid  内核和initramfs所在的分区uuid
  # $3 rootfs uuid  运行时真正的 rootfs 的分区 uuid，用于传给内核参数
  # $4 kernel path  内核路径
  # $5 initramfs path  initramfs路径
  # $6 menu title  显示标题
  # $7 extra kernel param 额外内核参数
  pt_type="$1"
  boot_uuid="$2"
  rootfs_uuid="$3"
  kernel_path="$4"
  initramfs_path="$5"
  title="$6"
  extra_param="$7"
  
  disk_mod="part_gpt"
  [ "$pt_type" == "dos" ] && disk_mod="part_msdos"
  
  printf "
menuentry '%s' {
	load_video
	set gfxpayload=keep
	insmod gzio
	insmod %s
	insmod ext2
	search --no-floppy --fs-uuid --set=root %s
	echo 'Loading Linux linux ...'
	linux	%s root=UUID=%s %s
	echo 'Loading initial ramdisk ...'
	initrd %s
}
" "$title" "$disk_mod" "$boot_uuid" "$kernel_path" "$rootfs_uuid" "$extra_param" "$initramfs_path"
}

main(){
  cat "$SHELLDIR/grub.cfg"
  print_grub_menuentry "$@"
}

main "$@"


