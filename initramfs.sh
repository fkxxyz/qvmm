#!/bin/bash
set -e


cmd_make(){
  # 将一个目录打包成 initramfs.img
  # $1 需要打包的根目录
  # $2 输出 initramfs.img 的路径
  # $3 压缩命令（默认为 gzip）
  zcmd="${3:-gzip}"

  fakeroot --version > /dev/null
  cpio --version > /dev/null
  "$zcmd" --version > /dev/null
  (cd "$1"; find . | fakeroot cpio -oH newc | "$zcmd") > "$2"
}

cmd_extract(){
  # 将一个 initramfs.img 解压到指定目录 
  # $1 需要解压的 initramfs.img
  # $2 输出目录
  # $3 cat 命令（默认为 zcat）
  catcmd="${3:-zcat}"

  "$catcmd" --version > /dev/null
  cpio --version > /dev/null
  mkdir -p "$2"
  (cd "$2"; cpio -i) < <("$catcmd" "$1")
}

cmd_install_modules(){
  # 安装内核模块到 rootfs
  # $1 源 /lib/modules 目录
  # $2 目标 rootfs
  # $* 模块名（会安装所有的 "/<module name>.ko"）
  src_modules="$1"
  rootfs="$2"
  [ "$src_modules" ] || return 1
  [ "$rootfs" ] || return 1
  shift 2
  local modules=("$@")

  local regex_mod='::%%reserve%%::'
  local mod
  for mod in "${modules[@]}"; do
    regex_mod="${regex_mod}\\|${mod}"
  done
  # shellcheck disable=SC2185
  (cd "$src_modules"; find -type f -regex ".*/\\($regex_mod\\)\\.ko\\(\\..\+\\)?") | xargs -i \
    install -Dm644 "$src_modules/{}" "$rootfs/lib/modules/{}"
}

cmd_help(){
  printf 'Usage: %s COMMAND
initramfs builder.

Commands:
  make <rootfs> <dist initramfs>
  extract <src initramfs> <dist rootfs>

  install_modules <src modules path> <dist rootfs> <modules name>..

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

