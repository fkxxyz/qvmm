#!/bin/bash
set -e

cmd_print_rcS() {
  printf '#!/bin/sh

# mount devices
mount -a

# create devices
echo "/sbin/mdev" > /proc/sys/kernel/hotplug
mdev -s

echo "Hello, I am busybox."
'
}

cmd_print_inittab() {
  printf '%s' '# /etc/inittab init(8) configuration for BusyBox
#
# Copyright (C) 1999-2004 by Erik Andersen <andersen@codepoet.org>
#
# Boot-time system configuration/initialization script.
# This is run first except when booting in single-user mode.
#
::sysinit:/etc/init.d/rcS

# /bin/sh invocations on selected ttys
#
# Note below that we prefix the shell commands with a "-" to indicate to the
# shell that it is supposed to be a login shell.  Normally this is handled by
# login, but since we are bypassing login in this case, BusyBox lets you do
# this yourself...
#
# Start an "askfirst" shell on the console (whatever that may be)
::askfirst:-/bin/sh
# Start an "askfirst" shell on /dev/tty2-4
tty2::askfirst:-/bin/sh
tty3::askfirst:-/bin/sh
tty4::askfirst:-/bin/sh

# /sbin/getty invocations for selected ttys
tty4::respawn:/sbin/getty 38400 tty5
tty5::respawn:/sbin/getty 38400 tty6

# Example of how to put a getty on a serial line (for a terminal)
#::respawn:/sbin/getty -L ttyS0 9600 vt100
#::respawn:/sbin/getty -L ttyS1 9600 vt100
#
# Example how to put a getty on a modem line.
#::respawn:/sbin/getty 57600 ttyS2

# Stuff to do when restarting the init process
::restart:/sbin/init

# Stuff to do before rebooting
::ctrlaltdel:/sbin/reboot
::shutdown:/bin/umount -a -r
::shutdown:/sbin/swapoff -a
'
}

cmd_install_rootfs(){
  # $1 目标 rootfs
  rootfs="$1"
  [ "$rootfs" ] || return 1
  mkdir -p "$rootfs"
  (
    cd "$rootfs"
    mkdir -p usr/{bin,lib/modules,local} etc dev proc sys tmp var run
    ln -s lib usr/lib64
    ln -s bin usr/sbin
    ln -s usr/bin bin
    ln -s usr/bin sbin
    ln -s usr/lib lib
    ln -s usr/lib lib64
  )
}

cmd_install_busybox(){
  # 安装 busybox 到目录
  # $1 目标 bin 目录
  local bin="$1"
  [ "$bin" ] || return 1

  # 确保 busybox 镜像存在
  local busybox_tag="busybox:latest"
  if ! docker image inspect "$busybox_tag" >/dev/null 2>&1; then
    docker pull "$busybox_tag"
  fi

  # 从镜像中解压出 busybox
  local container
  container="busybox_tmp_$(date '+%F-%H-%M-%S-%N')"
  docker container create --name "$container" "$busybox_tag" ''
  mkdir -p "$bin"
  docker container cp "${container}:/bin/busybox" "$bin/busybox"
  docker container rm "$container"
  test -x "$bin/busybox"

  # 链接所有命令
  "$bin/busybox" --list | grep -v '^busybox$' | xargs -I {} ln -s busybox "$bin/{}"
}

cmd_install_zstd(){
  # 安装 zstd 到 rootfs
  # $1 目标 rootfs
  rootfs="$1"
  [ "$rootfs" ] || return 1

  # 确保 alpine 镜像存在
  local alpine_tag="alpine:latest"
  if ! docker image inspect "$alpine_tag" >/dev/null 2>&1; then
    docker pull "$alpine_tag"
  fi

  # 创建包含 zstd 的镜像
  local image_tag="alpine-zstd:latest"
  docker image build -t "$image_tag" - <<< "
FROM alpine:latest
RUN sed -i 's/dl-cdn.alpinelinux.org/mirrors.bfsu.edu.cn/g' /etc/apk/repositories
RUN apk update
RUN apk add zstd
entrypoint [ \"/usr/bin/zstd\" ]
"

  # 从镜像中复制出 zstd 二进制及其依赖
  local container
  container="busybox_tmp_container_$(date '+%F-%H-%M-%S-%N')"
  docker container create --name "$container" "$image_tag" ''
  mkdir -p "$rootfs/usr/bin"
  docker container cp "${container}:/usr/bin/zstd" "$rootfs/usr/bin/zstd"
  mkdir -p "$rootfs/lib"
  docker container cp "${container}:/lib/ld-musl-x86_64.so.1" "$rootfs/lib/ld-musl-x86_64.so.1"
  docker container rm "$container"
}

cmd_build() {
  # 构建 busybox 系统
  # $1 目标 rootfs
  rootfs="$1"
  [ "$rootfs" ] || return 1
  cmd_install_rootfs "$rootfs"
  cmd_install_busybox "$rootfs/usr/bin"
  cmd_install_zstd "$rootfs"
  install -Dm644 /dev/stdin "$rootfs/etc/inittab" < <(cmd_print_inittab)
  install -Dm755 /dev/stdin "$rootfs/etc/init.d/rcS" < <(cmd_print_rcS)
}

cmd_help(){
  printf 'Usage: %s COMMAND
busybox rootfs builder.

Commands:
  build <dest rootfs>

  install_rootfs <dist rootfs>
  install_busybox <bin path>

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

