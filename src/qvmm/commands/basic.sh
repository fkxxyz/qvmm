#!/bin/bash
set -e

cmd_list() {
  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 获取状态
  parse_hostfwd "$scheme_json"
  get_status "$VM_PATH" "$VM_UUID"

  # 确保有机器
  if [ "${#vm_list[@]}" == "0" ]; then
    echo "no virtual machines" >&2
    return
  fi

  # 列表
  printf '%-12s%8s%8s%8s\n' "VM Name" "Status" "Pid" "Ports"
  local name status
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      status="running"
    else
      status="stopped"
    fi
    local ports=""
    for ((i = 0; i < ${#VM_HOSTFWD_NAME[@]}; i++)); do
      ports="${ports}${VM_HOSTFWD_NAME[$i]}=${vm_status["port-vm-${name}-${VM_HOSTFWD_NAME[$i]}"]} "
    done
    printf '%-12s%8s%8s%s\n' \
      "${name}" \
      "${status}" \
      "${vm_status["pid-vm-${name}"]}" \
      "   ${ports}"
  done
}

cmd_create() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ -d "$vm_dir" ]; then
    echo "virtual machine already exists: $name" >&2
    return 1
  fi
  mkdir "$vm_dir"
}

cmd_path() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 2
  fi
  echo "$vm_dir"
}

cmd_exist() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ -d "$vm_dir" ]; then
    printf '1\n'
  else
    printf '0\n'
  fi
}

