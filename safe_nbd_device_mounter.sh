#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"

CONNECTED_NBD_DIR="${CONNECTED_NBD_DIR:-/tmp/connected_nbd_devices}"


cmd_umount(){
  # 卸载此设备对应的所有的挂载点
  # $1 nbd device
  local nbd_device="$1"
  
  test "${nbd_device:0:5}" == "/dev/"
  
  local device
  while IFS='' read -r device; do
    "$SHELLDIR/sudo.sh" docker_systemd_run_sudo umount "$device"
  done < <(mount | grep "^$nbd_device" | cut -d' ' -f1 | tac)
}

cmd_disconnect_all() {
  mkdir -p "$CONNECTED_NBD_DIR"
  local nbdf
  while IFS='' read -r nbdf; do
    cmd_disconnect "/dev/$nbdf"
  done < <(ls -t1 "$CONNECTED_NBD_DIR")
}

cmd_disconnect() {
  # $1 nbd device
  local nbd_device="$1"
  
  test "${nbd_device:0:5}" == "/dev/"
  
  mkdir -p "$CONNECTED_NBD_DIR"
  
  # 卸载此设备对应的所有的挂载点
  cmd_umount "$nbd_device"
  
  # 断开此设备
  "$SHELLDIR/sudo.sh" docker_sudo qemu-nbd --disconnect "$nbd_device"
  rm -f "$CONNECTED_NBD_DIR/${nbd_device:5}"
}

cmd_connect() {
  # $1 virtual disk file
  local disk_file="$1"
  
  local disk_real_file
  disk_real_file="$(readlink -f "$disk_file")"
  
  mkdir -p "$CONNECTED_NBD_DIR"
  
  # 加载 nbd 模块
  if [ ! -e "/sys/class/block/nbd0" ]; then
    "$SHELLDIR/sudo.sh" docker_sudo modprobe nbd
  fi
  
  # 判断该文件是否已被连接
  local record_nbds
  record_nbds="$(find "$CONNECTED_NBD_DIR" -maxdepth 1 -type f -name 'nbd*')"
  if [ "$record_nbds" ]; then
    local IFS=$'\n'
    for record_nbd in $record_nbds; do
      if [ "$(cat "$record_nbd")" == "$disk_real_file" ]; then
        local nbdf
        nbdf="$(basename "$record_nbd")"
        if [ "$(cat "/sys/class/block/$nbdf/size")" != "0" ]; then
          local nbd_device
          nbd_device="/dev/$nbdf"
          cmd_umount "$nbd_device"
          echo "$nbd_device"
          return
        fi
      fi
    done
  fi
  
  # 寻找一个空闲的 nbd 设备
  local nbdstat
  for nbdstat in /sys/class/block/nbd*; do
    local nbd_size
    nbd_size="$(cat "$nbdstat/size")"
    if [ "$nbd_size" == "0" ] ; then
      local nbd_device
      nbd_device="/dev/$(basename "$nbdstat")"
      break
    fi
  done
  
  # 挂载该设备
  "$SHELLDIR/sudo.sh" docker_systemd_run_sudo qemu-nbd --connect="$nbd_device" --cache=writethrough "$disk_real_file"
  
  # 记录该设备已挂载
  printf '%s' "$disk_real_file" > "$CONNECTED_NBD_DIR/${nbd_device:5}"
  
  echo "$nbd_device"
}

cmd_help(){
  printf 'Usage: %s COMMAND

Commands:
  umount
  disconnect_all
  disconnect
  connect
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

