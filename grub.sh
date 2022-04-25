#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"

print_grub_menuentry(){
  # 生成 grub.cfg 菜单入口
  # $1 分区表类型 (dos/gpt)
  # $2 search root command  搜索内核所在分区并设为 root 变量的 grub.cfg 语句
  # $3 kernel path  内核路径
  # $4 initramfs path  initramfs路径
  # $5 menu title  显示标题
  # $6 extra kernel param 额外内核参数
  local pt_type="$1"
  local search_root_cmd="$2"
  local kernel_path="$3"
  local initramfs_path="$4"
  local title="$5"
  local extra_param="$6"

  local disk_mod="part_gpt"
  [ "$pt_type" == "dos" ] && disk_mod="part_msdos"

  printf "
menuentry '%s' {
	load_video
	set gfxpayload=keep
	insmod gzio
	insmod %s
	insmod ext2
	%s
	echo 'Loading Linux linux ...'
	linux	%s root=UUID=%s %s
	echo 'Loading initial ramdisk ...'
	initrd %s
}
" "$title" "$disk_mod" "$search_root_cmd" "$kernel_path" "$extra_param" "$initramfs_path"
}

cmd_gen_config() {
  cat "$SHELLDIR/grub.cfg"
  print_grub_menuentry "$@"
}

cmd_install_legacy() {
  # 传统方式引导 grub 的安装
  # $1 boot directory  引导的目录（grub目录存放位置）
  # $2 device  块设备
  local boot_directory="$1"
  local device="$2"
  sudo grub-install --target=i386-pc --boot-directory="$boot_directory" "$device"
}

cmd_install_uefi() {
  # UEFI 方式引导 grub 的安装
  # $1 boot directory  引导的目录（grub目录存放位置）
  # $2 esp root  esp分区的挂载点
  local boot_directory="$1"
  local esp_root="$2"
  sudo grub-install --target=x86_64-efi --removable --boot-directory="$boot_directory" --efi-directory="$esp_root"
}

cmd_example() {
  # 生成示例虚拟磁盘
  # $1 disk img  要生成的示例磁盘路径
  local disk_img="$1"

  # 创建磁盘镜像
  qemu-img create -f raw "$disk_img" 32M

  # 磁盘分区
  printf 'o\nn\np\n1\n2048\n\nt\n0b\nw\n' | fdisk "$disk_img"

  # 连接磁盘镜像
  local loop_device
  loop_device="$("$SHELLDIR/safe_loop_mounter.sh" connect "$disk_img")"

  # 格式化分区
  local p_device="/dev/mapper/${loop_device##*/}p1"
  sudo mkfs.vfat "$p_device"

  # 挂载分区
  local tmp_example_mnt
  tmp_example_mnt="$(mktemp -d /tmp/grub_example_mnt_XXXXXXX)"
  sudo mount "$p_device" "$tmp_example_mnt"

  # 安装 grub
  cmd_install_legacy "$tmp_example_mnt" "$loop_device"
  cmd_install_uefi "$tmp_example_mnt" "$tmp_example_mnt"

  # 卸载分区
  sudo umount "$tmp_example_mnt"
  rm -rf "$tmp_example_mnt"

  # 断开磁盘镜像
  "$SHELLDIR/safe_loop_mounter.sh" disconnect "$loop_device"
}

cmd_run() {
  # 用 qemu 测试示例虚拟磁盘
  # $1 disk img  示例磁盘路径
  # $2 启动方式 (dos/gpt)
  local disk_img="$1"
  local pt_type="$2"
  shift 2
  qemu_args=(
    -m 512
    -machine "pc-q35-5.1,accel=kvm"
    -drive "file=$disk_img,format=raw,index=0,media=disk"
  )
  [ "$pt_type" == "gpt" ] && qemu_args+=(-bios /usr/share/ovmf/x64/OVMF.fd)
  exec qemu-system-x86_64 \
    "${qemu_args[@]}"
    "$@"
}

cmd_help(){
  printf 'Usage: %s COMMAND
Virtial machines manager.
Require the SCHEME variable, which is the path of the scheme file

Commands:
  gen_config ...

  install_legacy <boot_directory> <device>
  install_uefi <boot_directory> <esp_root>

  example <disk_img>
  run <disk_img> <dos|gpt> <qemu_args>...

  help
' "$0"
}

main(){
  local cmd="$1"
  shift 2>/dev/null || true
  [ "$cmd" == "" ] && cmd=help  # default command
  [ "$cmd" == "-h" ] || [ "$cmd" == "--help" ] && cmd=help
  if ! type "cmd_$cmd" >/dev/null 2>&1; then
    cmd_help
    return 1
  fi
  cmd_$cmd "$@"
}

main "$@"


