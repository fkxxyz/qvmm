#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"


cmd_build() {
  # 构建
  # $1 kernel id
  # $2 config id
  # $3 输出 kernel 的路径
  # $4 输出 initramfs.img 的路径
  # $5 输出 modules 的路径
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
  if [ ! -f "${SHELLDIR}/boot/${config_id}.sh" ]; then
    echo "Unsupported kernel: $id" >&2
    return 1
  fi

  # 读取配置
  local boot_modules
  local boot_init
  source "$SHELLDIR/boot/${config_id}.sh"

  # 拉取内核
  "$SHELLDIR/kernel_fetcher.sh" fetch "$kernel_id" "$dest_kernel" "$modules"

  # 生成 initramfs.img
  tmp_rootfs="$(mktemp -d /tmp/tmp_initramfs_rootfs_XXXXXXX)"
  "$SHELLDIR/busybox_rootfs.sh" install_rootfs "$tmp_rootfs"
  "$SHELLDIR/busybox_rootfs.sh" install_busybox "$tmp_rootfs/usr/bin"
  "$SHELLDIR/busybox_rootfs.sh" install_zstd "$tmp_rootfs"
  "$SHELLDIR/initramfs.sh" install_modules "$modules" "$tmp_rootfs" "${boot_modules[@]}"
  find "$tmp_rootfs/lib/modules" -type f -name '*.zst' -exec zstd -d --rm {} \;
  install -Dm755 /dev/stdin "$tmp_rootfs/init" <<< "$boot_init"
  "$SHELLDIR/initramfs.sh" make "$tmp_rootfs" "$dest_initramfs"
  rm -rf "$tmp_rootfs"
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
    -m 512
    -machine "pc-q35-5.1,accel=kvm"
    "-kernel" "$kernel"
    "-initrd" "$initramfs"
  )
  [ "$pt_type" == "gpt" ] && qemu_args+=(-bios /usr/share/ovmf/x64/OVMF.fd)
  exec qemu-system-x86_64 \
    "${qemu_args[@]}"
    "$@"
}

cmd_help(){
  printf 'Usage: %s COMMAND
linux boot writer.

Commands:
  build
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

