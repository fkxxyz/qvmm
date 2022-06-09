#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"

CONNECTED_LOOP_DIR="${CONNECTED_LOOP_DIR:-/tmp/connected_loop_devices}"


cmd_umount(){
  # 卸载此设备对应的所有的挂载点
  # $1 loop device
  local loop_device="$1"
  
  test "${loop_device:0:5}" == "/dev/"
  
  local device
  while IFS='' read -r device; do
    "$SHELLDIR/sudo.sh" docker_sudo umount "$device"
  done < <(
    mount | grep "^$loop_device" | cut -d' ' -f1 | tac
    mount | grep "^/dev/mapper/${loop_device##*/}" | cut -d' ' -f1 | tac
  )
}

cmd_disconnect_all() {
  mkdir -p "$CONNECTED_LOOP_DIR"
  local loopdf
  while IFS='' read -r loopdf; do
    cmd_disconnect "/dev/$loopdf"
  done < <(ls -t1 "$CONNECTED_LOOP_DIR")
}

cmd_disconnect() {
  # $1 loop device
  local loop_device="$1"
  
  test "${loop_device:0:5}" == "/dev/"
  
  mkdir -p "$CONNECTED_LOOP_DIR"
  
  # 卸载此设备对应的所有的挂载点
  cmd_umount "$loop_device"
  
  # 断开此设备
  "$SHELLDIR/sudo.sh" docker_sudo kpartx -d "$loop_device"
  "$SHELLDIR/sudo.sh" docker_sudo losetup -d "$loop_device"
  rm -f "$CONNECTED_LOOP_DIR/${loop_device:5}"
}

cmd_connect() {
  # $1 virtual disk file
  local disk_file="$1"
  
  local disk_real_file
  disk_real_file="$(readlink -f "$disk_file")"
  
  mkdir -p "$CONNECTED_LOOP_DIR"
  
  # 加载 nbd 模块
  if [ ! -d "/sys/class/block/loop0" ]; then
    "$SHELLDIR/sudo.sh" docker_sudo modprobe loop
  fi
  
  # 判断该文件是否已被连接
  local record_loopds
  record_loopds="$(find "$CONNECTED_LOOP_DIR" -maxdepth 1 -type f -name 'loop*')"
  if [ "$record_loopds" ]; then
    local IFS=$'\n'
    for record_loopd in $record_loopds; do
      if [ "$(cat "$record_loopd")" == "$disk_real_file" ]; then
        local loopdf
        loopdf="$(basename "$record_loopd")"
        if [ "$(cat "/sys/class/block/$loopdf/size")" != "0" ]; then
          local loop_device
          loop_device="/dev/$loopdf"
          cmd_umount "$loop_device"
          echo "$loop_device"
          return
        fi
      fi
    done
  fi
  
  # 寻找一个空闲的 nbd 设备
  local loopdstat
  for loopdstat in /sys/class/block/loop*; do
    local loopd_size
    loopd_size="$(cat "$loopdstat/size")"
    if [ "$loopd_size" == "0" ] ; then
      local loop_device
      loop_device="/dev/$(basename "$loopdstat")"
      break
    fi
  done
  
  # 挂载该设备
  "$SHELLDIR/sudo.sh" docker_sudo losetup "$loop_device" "$disk_real_file"
  "$SHELLDIR/sudo.sh" docker_systemd_run_sudo kpartx -av "$loop_device" > /dev/null
  
  # 记录该设备已挂载
  printf '%s' "$disk_real_file" > "$CONNECTED_LOOP_DIR/${loop_device:5}"
  
  echo "$loop_device"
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

