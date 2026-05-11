#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"
ROOTDIR="$(readlink -f "$SHELLDIR/../..")"


cmd_build() {
  # 构建
  # $1 kernel id
  # $2 config id
  # $3 输出 kernel 的路径
  # $4 输出 initramfs.img 的路径
  # $5 输出 modules 的路径
  # $@ 额外 docker build 参数
  local kernel_id="$1"
  local config_id="$2"
  local dest_kernel="$3"
  local dest_initramfs="$4"
  local modules="$5"
  [ "$kernel_id" ] || return 1
  [ "$config_id" ] || return 1
  [ "$dest_kernel" ] || return 1
  [ "$dest_initramfs" ] || return 1
  [ "$modules" ] || return 1
  shift 5
  if [ ! -f "${ROOTDIR}/assets/boot/${config_id}.sh" ]; then
    echo "Unsupported boot config: $config_id" >&2
    return 1
  fi

  # 读取配置
  local boot_modules
  local boot_init
  source "$ROOTDIR/assets/boot/${config_id}.sh"

  # 拉取内核
  "$SHELLDIR/kernel_fetcher.sh" fetch "$kernel_id" "$dest_kernel" "$modules" "$@"

  # 生成 initramfs.img
  tmp_rootfs="$(mktemp -d /tmp/tmp_initramfs_rootfs_XXXXXXX)"
  "$SHELLDIR/busybox_rootfs.sh" install_rootfs "$tmp_rootfs"
  "$SHELLDIR/busybox_rootfs.sh" install_busybox "$tmp_rootfs/usr/bin"
  "$SHELLDIR/busybox_rootfs.sh" install_zstd "$tmp_rootfs"
  "$SHELLDIR/kernel_fetcher.sh" get_modules "$kernel_id" "$tmp_rootfs" "${boot_modules[@]}"
  find "$tmp_rootfs/lib/modules" -type f -name '*.zst' -exec zstd -d --rm {} \;
  install -Dm755 /dev/stdin "$tmp_rootfs/init" <<< "$boot_init"
  "$SHELLDIR/initramfs.sh" make "$tmp_rootfs" "$dest_initramfs"
  rm -rf "$tmp_rootfs"
}

cmd_boot() {
  # 为 rootfs 安装内核、initramfs、grub 引导
  # $1 kernel id
  # $2 config id
  # $3 引导器（如 grub）
  # $4 目标 esp 目录
  # $5 目标 rootfs
  # $6 引导设备
  # $@ 额外 docker build 参数
  local kernel_id="$1"
  local config_id="$2"
  local bootloader="$3"
  local esp="$4"
  local rootfs="$5"
  local boot_device="$6"
  [ "$kernel_id" ] || return 1
  [ "$config_id" ] || return 1
  [ "$bootloader" ] || return 1
  [ "$esp" ] || return 1
  [ "$rootfs" ] || return 1
  [ "$boot_device" ] || return 1
  shift 6

  # 目前只支持 grub
  if [ "$bootloader" != "grub" ]; then
    echo "Unsupported bootloader: $bootloader" >&2
    return 1
  fi

  # 检查 ESP 分区
  local esp_s="${esp//\//\\\/}"
  local esp_device
  esp_device="$(mount | sed -nE "/.* on $esp_s /{s/(.*) on $esp_s .*/\\1/g;p}" | tail -1)"
  if [ ! "$esp_device" ]; then
    echo "not a mount point: $esp" >&2
    return 1
  fi

  # 检查 rootfs 分区
  echo "$rootfs"
  local rootfs_s="${rootfs//\//\\\/}"
  local rootfs_device
  rootfs_device="$(mount | sed -nE "/.* on $rootfs_s /{s/(.*) on $rootfs_s .*/\\1/g;p}" | tail -1)"
  if [ ! "$rootfs_device" ]; then
    echo "not a mount point: $rootfs" >&2
    return 1
  fi

  # 获取 rootfs 分区的 uuid
  local rootfs_uuid
  rootfs_uuid="$(lsblk "$rootfs_device" -n -o UUID)"

  # 安装 grub
  if [ "$boot_device" ]; then
    sudo "$SHELLDIR/grub.sh" install_legacy "$esp" "$boot_device"
  fi
  sudo "$SHELLDIR/grub.sh" install_uefi "$esp" "$esp"

  # 安装内核与 initramfs
  cmd_build "$kernel_id" "$config_id" "$esp/vmlinuz" "$esp/initramfs.img" "$rootfs/lib/modules" "$@"

  # 生成 grub.cfg
  "$SHELLDIR/grub.sh" gen_config '' "/vmlinuz" "/initramfs.img" "$kernel_id" "root=UUID=$rootfs_uuid console=ttyS0" | \
    sudo install -Dm644 /dev/stdin "$esp/grub/grub.cfg"
}

cmd_iso() {
  # 生成 grub + busybox 的示例 iso
  # $1 kernel id
  # $2 dest_iso  输出 iso 文件
  local kernel_id="$1"
  local dest_iso="$2"
  [ "$kernel_id" ] || return 1
  [ "$dest_iso" ] || return 1

  # 建立临时目录
  local tmp_isofs
  tmp_isofs="$(mktemp -d /tmp/tmp_isofs_XXXXXXXX)"

  # 建立 busybox 的 rootfs
  "$SHELLDIR/busybox_rootfs.sh" build "$tmp_isofs/rootfs"
  touch "$tmp_isofs/rootfs/etc/fstab"

  # 安装内核与 initramfs
  rm -rf "$tmp_isofs/rootfs/lib/modules"
  cmd_build "$kernel_id" iso "$tmp_isofs/vmlinuz" "$tmp_isofs/initramfs.img" "$tmp_isofs/rootfs/lib/modules"
  rm -rf "$tmp_isofs/rootfs/lib/modules"

  # 生成 rootfs 的 squashfs 文件
  (cd "$tmp_isofs/rootfs"; fakeroot mksquashfs . ../rootfs.sfs)
  rm -rf "$tmp_isofs/rootfs"

  # 安装 grub
  local label="BUSYBOX"
  # "$SHELLDIR/grub.sh" install_iso_uefi "$tmp_isofs" "$label"

  # 生成 grub.cfg
  "$SHELLDIR/grub.sh" gen_config 'search --file --set=root /rootfs.sfs
	probe --set=iso_uuid --fs-uuid ${root}' "/vmlinuz" "/initramfs.img" "busybox" \
    "iso_root=LABEL=${label} root_img=rootfs.sfs" | \
    install -Dm644 /dev/stdin "$tmp_isofs/boot/grub/grub.cfg"

  # 制作出 iso
  # mkisofs -o "$dest_iso" \
  #  -R -J -d -N \
  #  -hide-rr-moved \
  #  -no-emul-boot \
  #  -eltorito-platform efi \
  #  -eltorito-boot EFI/BOOT/efiboot.img \
  #  -V "$label" \
  #  -A "EFI Boot ISO Test"  \
  #  "$tmp_isofs"
  grub-mkrescue -o "$dest_iso" "$tmp_isofs" -- -volid "$label"

  # 清理临时目录
  rm -rf "$tmp_isofs"
}

cmd_run() {
  # 用 qemu 测试示例虚拟磁盘
  # $1 内核路径  示例磁盘路径
  # $2 initramfs路径 (dos/gpt)
  # $3 启动方式 (dos/gpt)
  local kernel="$1"
  local initramfs="$2"
  local pt_type="$3"
  shift 3
  qemu_args=(
    -m 2048
    -smp 4,sockets=4,cores=1,threads=1
    -machine "pc-q35-5.1,accel=kvm"
    "-kernel" "$kernel"
    "-initrd" "$initramfs"
  )
  [ "$pt_type" == "gpt" ] && qemu_args+=(-bios /usr/share/ovmf/x64/OVMF.fd)
  exec qemu-system-x86_64 \
    "${qemu_args[@]}" \
    "$@"
}

cmd_help(){
  printf 'Usage: %s COMMAND
linux boot writer.

Commands:
  build
  boot
  run <kernel> <initramfs> <dos|gpt> <qemu_args>...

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
