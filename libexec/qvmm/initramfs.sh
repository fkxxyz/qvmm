#!/bin/bash
set -e


cmd_make(){
  # 将一个目录打包成 initramfs.img
  # $1 需要打包的根目录
  # $2 输出 initramfs.img 的路径
  # $3 压缩命令（默认为 gzip）
  local zcmd="${3:-gzip}"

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
  local catcmd="${3:-zcat}"

  "$catcmd" --version > /dev/null
  cpio --version > /dev/null
  mkdir -p "$2"
  (cd "$2"; cpio -i) < <("$catcmd" "$1")
}

add_module() {
  # 添加内核模块及其依赖到 map
  # $1 root  包含 /lib/modules 的根目录
  # $2 kernel version 内核版本
  # $3 module 内核模块名称
  local root="$1"
  local kernel_version="$2"
  local module="$3"
  while IFS=':= ' read -r -d '' field value; do
    case "$field" in
        filename)
            if [[ "$value" = /* ]]; then
                modpaths["$module"]="$value"
            fi
            ;;
        depends)
            IFS=',' read -r -a deps <<< "$value"
            for dep in "${deps[@]}"; do
              add_module "$root" "$kernel_version" "$dep"
            done
            ;;
        softdep)
            read -ra softdeps <<<"$value"
            for module in "${softdeps[@]}"; do
                [[ $module == *: ]] && continue
                add_module "$root" "$kernel_version" "$module"
            done
            ;;
    esac
  done < <(modinfo -b "$root" -k "$kernel_version" -0 "$module" 2>/dev/null)
}

declare -A modpaths

cmd_install_modules(){
  # 安装内核模块到 rootfs
  # $1 源 /lib/modules 目录
  # $2 目标 rootfs
  # $* 模块名（会安装所有的 "/<module name>.ko"）
  local src_modules="$1"
  local rootfs="$2"
  [ "$src_modules" ] || return 1
  [ "$rootfs" ] || return 1
  shift 2
  local modules=("$@")

  # 获取内核版本
  kernel_version="$(ls -1 "$src_modules" | head -1)"

  # 生成临时根目录以便 modinfo 调用
  local tmp_rootfs
  tmp_rootfs="$(mktemp -d "/tmp/tmp_rootfs_XXXXXXXX")"
  mkdir "$tmp_rootfs/lib"
  ln -s "$(realpath "$src_modules")" "$tmp_rootfs/lib/modules"

  # 添加所有模块到 map 中
  local mod
  for mod in "${modules[@]}"; do
    add_module "$tmp_rootfs" "$kernel_version" "$mod"
  done

  # 复制所有所需模块到目标目录
  for mod in "${!modpaths[@]}"; do
    if [[ "${modpaths[$mod]}" =~ \.zst$ ]]; then
       # zst 格式自动解压
      zstd -cd "${modpaths[$mod]}" | install -Dm644 /dev/stdin "${rootfs}${modpaths[$mod]:${#tmp_rootfs}:$(( ${#modpaths[$mod]} - ${#tmp_rootfs} - 4))}"
    else
      install -Dm644 "${modpaths[$mod]}" "${rootfs}${modpaths[$mod]:${#tmp_rootfs}}"
    fi
  done

  rm -rf "$tmp_rootfs"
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

