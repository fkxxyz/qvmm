#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"


cmd_build() {
  # 构建 sshd 系统
  # $1 发行版
  # $2 目标 rootfs
  local release="$1"
  [ "$release" ] || return 1
  local rootfs="$2"
  [ "$rootfs" ] || return 1
  if [ ! -f "${SHELLDIR}/rootfs/${release}.Dockerfile" ]; then
    echo "Unsupported release: $release" >&2
    return 1
  fi

  # 创建包含 sshd 的镜像
  local image_tag="${release}-sshd:latest"
  docker image build -t "$image_tag" - < "${SHELLDIR}/rootfs/${release}.Dockerfile"

  # 从镜像中复制出所有文件
  local container
  container="tmp_container_$(date '+%F-%H-%M-%S-%N')"
  docker container create --name "$container" "$image_tag" ''
  mkdir -p "$rootfs"
  docker container cp "$container:/" "$rootfs"
  rm -f "$rootfs/.dockerenv"
  printf 'localhost\n' | install -Dm644 /dev/stdin "$rootfs/etc/hostname"
  local resolv_override="$rootfs/etc/resolv.conf.override"
  if [ -e "$resolv_override" ] || [ -h "$resolv_override" ]; then
    mv "$resolv_override" "$rootfs/etc/resolv.conf"
  fi
  docker container rm "$container"
}

cmd_help(){
  printf 'Usage: %s COMMAND
alpine sshd rootfs builder.

Commands:
  build <dest rootfs>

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

