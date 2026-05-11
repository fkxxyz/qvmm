#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"
ROOTDIR="$(readlink -f "$SHELLDIR/../..")"

print_grub_menuentry(){
  # 生成 grub.cfg 菜单入口
  # $1 search root command  搜索内核所在分区并设为 root 变量的 grub.cfg 语句
  # $2 kernel path  内核路径
  # $3 initramfs path  initramfs路径
  # $4 menu title  显示标题
  # $5 extra kernel param 额外内核参数
  local search_root_cmd="$1"
  local kernel_path="$2"
  local initramfs_path="$3"
  local title="$4"
  local extra_param="$5"

  printf "
menuentry '%s' {
	load_video
	set gfxpayload=keep
	insmod gzio
	insmod part_gpt
	insmod part_msdos
	insmod ext2
	%s
	echo 'Loading Linux linux ...'
	linux	%s %s
	echo 'Loading initial ramdisk ...'
	initrd %s
}
" "$title" "$search_root_cmd" "$kernel_path" "$extra_param" "$initramfs_path"
}

cmd_gen_config() {
  cat "$ROOTDIR/assets/grub/grub.cfg"
  print_grub_menuentry "$@"
}

cmd_install_legacy() {
  # 传统方式引导 grub 的安装
  # $1 boot directory  引导的目录（grub目录存放位置）
  # $2 device  块设备
  local boot_directory="$1"
  local device="$2"
  grub-install --target=i386-pc --boot-directory="$boot_directory" "$device"
}

cmd_install_uefi() {
  # UEFI 方式引导 grub 的安装
  # $1 boot directory  引导的目录（grub目录存放位置）
  # $2 esp root  esp分区的挂载点
  local boot_directory="$1"
  local esp_root="$2"

  # grub-install --target=x86_64-efi --removable --boot-directory="$boot_directory" --efi-directory="$esp_root" -v
  # return

  # 确定 grub 目录所在挂载点以及相对于挂载点的相对路径
  local grub_mountpoint grub_path
  grub_mountpoint="$(df --output=target "$boot_directory" | tail -1)"
  grub_path="$(readlink -f "$boot_directory")"
  grub_path="${grub_path:${#grub_mountpoint}}"

  # 检查 grub 分区
  local m_s="${grub_mountpoint//\//\\\/}"
  local m_device
  m_device="$(mount | sed -nE "/.* on $m_s /{s/(.*) on $m_s .*/\\1/g;p}" | tail -1)"
  if [ ! "$m_device" ]; then
    echo "not a block device mount point: $esp" >&2
    return 1
  fi

  # 获取 grub 分区的信息
  local grub_mountpoint_uuid
  grub_mountpoint_uuid="$(lsblk "$m_device" -n -o UUID)"

  # 生成 bootx64.efi
  printf '
search --no-floppy --fs-uuid %s --set root
set prefix=($root)%s/grub

configfile /grub.cfg
' "$grub_mountpoint_uuid" "$grub_path" | install -Dm644 /dev/stdin "$esp_root/EFI/BOOT/grub-stub.cfg"
  grub-mkimage \
    --output "$esp_root/EFI/BOOT/bootx64.efi" \
    --config "$esp_root/EFI/BOOT/grub-stub.cfg" \
    --prefix '/grub' \
    --format x86_64-efi \
    search search_fs_file search_fs_uuid search_label \
    part_gpt part_msdos \
    fat \
    minicmd extcmd \
    cat ls chain configfile echo halt reboot \
    ls lsefimmap lsefisystab lsmmap lspci lsacpi lssal \
    linux

  # 写入 grub 模块文件
  rm -rf "$boot_directory/grub/x86_64-efi"
  mkdir -p "$boot_directory/grub/x86_64-efi"
  cp /usr/lib/grub/x86_64-efi/*.mod "$boot_directory/grub/x86_64-efi"
}

cmd_install_iso_uefi() {
  # UEFI 方式引导 iso 中的 grub 的安装
  # $1 iso root  iso 根目录
  # $2 iso label  iso 标签
  local iso_root="$1"
  local iso_label="$2"
  [ "$iso_root" ] || return 1
  [ "$iso_label" ] || return 1

  # 参考 https://github.com/syzdek/efibootiso

  # 创建 bootx64.efi
  install -Dm644 /dev/null "$iso_root/EFI/BOOT/bootx64.efi"
  printf '
insmod all_video
insmod efi_gop
insmod efi_uga
insmod video_bochs
insmod video_cirrus

insmod iso9660
insmod udf

search --no-floppy --label %s --set root
set prefix=($root)/grub

configfile /grub.cfg
' "$iso_label" | install -Dm644 /dev/stdin "$iso_root/EFI/BOOT/grub-stub.cfg"
  grub-mkimage \
    -o "$iso_root/EFI/BOOT/bootx64.efi" \
    -c "$iso_root/EFI/BOOT/grub-stub.cfg" \
    -p /grub \
    -O x86_64-efi \
    efi_gop efi_uga efinet \
    all_video video video_bochs video_cirrus video_fb videoinfo \
    serial \
    terminfo terminal \
    search search_fs_file search_fs_uuid search_label \
    udf iso9660 ext2 fat exfat ntfs hfsplus \
    part_gpt part_msdos msdospart lvm diskfilter parttool probe \
    normal \
    acpi ohci uhci ahci ehci \
    cat ls chain configfile echo halt reboot \
    ls lsefimmap lsefisystab lsmmap lspci lsacpi lssal \
    linux
  rm -rf "$iso_root/EFI/BOOT/grub-stub.cfg"

  # 复制 grub 文件
  rm -rf "$iso_root/grub/x86_64-efi"
  mkdir -p "$iso_root/grub/x86_64-efi"
  cp /usr/lib64/grub/x86_64-efi/*.mod "$iso_root/grub/x86_64-efi"

  # 创建 esp 分区镜像
  dd if=/dev/zero of="$iso_root/EFI/BOOT/efiboot.img" bs=512 count=5760
  mkfs.msdos -F 12 -n "$iso_label" "$iso_root/EFI/BOOT/efiboot.img"
  mmd -i "$iso_root/EFI/BOOT/efiboot.img" ::EFI
  mmd -i "$iso_root/EFI/BOOT/efiboot.img" ::EFI/BOOT
  mcopy -i "$iso_root/EFI/BOOT/efiboot.img" "$iso_root/EFI/BOOT/bootx64.efi" ::EFI/BOOT/bootx64.efi
  rm "$iso_root/EFI/BOOT/bootx64.efi"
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
  sudo "$0" install_legacy "$tmp_example_mnt" "$loop_device"
  sudo "$0" install_uefi "$tmp_example_mnt" "$tmp_example_mnt"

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

cmd_iso() {
  # 生成示例 iso
  # $1 iso  输出示例iso路径
  local dest_iso="$1"

  # 建立临时目录
  local tmp_isofs
  tmp_isofs="$(mktemp -d /tmp/tmp_isofs_XXXXXXXX)"

  # 安装 grub
  local label="GRUB"
  cmd_install_iso_uefi "$tmp_isofs" "$label"

  # 制作出 iso
  mkisofs -o "$dest_iso" \
    -R -J -d -N \
    -hide-rr-moved \
    -no-emul-boot \
    -eltorito-platform efi \
    -eltorito-boot EFI/BOOT/efiboot.img \
    -V "$label" \
    -A "EFI Boot ISO Test"  \
    "$tmp_isofs"

  # 清理临时目录
  rm -rf "$tmp_isofs"
}

cmd_help(){
  printf 'Usage: %s COMMAND
Virtial machines manager.
Require the SCHEME variable, which is the path of the scheme file

Commands:
  gen_config ...

  install_legacy <boot_directory> <device>
  install_uefi <boot_directory> <esp_root>
  install_iso_uefi <iso_root> <iso_label>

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
