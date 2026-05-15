#!/bin/bash
set -e

# AUTO-GENERATED from Stage 1 bin/qvmm.
# This file intentionally contains only the legacy function/variable definitions
# (no repo-root resolution, no root guard, no final main "$@" invocation).


cmd_kernel() {
  # 列出所有支持的内核
  # shellcheck disable=SC2012
  "$SHELLDIR/libexec/qvmm/kernel_fetcher.sh" list
}

cmd_kernel_make() {
  # 创建 linux kernel 和 initramfs 到指定目录
  # $1 dist directory
  # $2 kernel id
  # $@ 额外 docker build 参数
  dist="$1"
  id="$2"
  [ "$dist" ] || return 1
  [ "$id" ] || return 1
  shift 2
  local tmp_modules
  tmp_modules="$(mktemp -d /tmp/qemu_vm_tmp_modules_XXXXXXX)"
  "$SHELLDIR/libexec/qvmm/boot.sh" build "$id" qemu "$dist/vmlinuz" "$dist/initramfs.img" "$tmp_modules/modules" "$@"

  if [ "$NO_BUILD_KERNEL_MODULES_DISK" != "1" ]; then
    # 创建临时的模块的磁盘镜像
    local tmp_module_disk="$(mktemp /tmp/qemu_vm_kernel-modules.ext4_XXXXXXXX.qcow2)"

    # 创建模块的磁盘镜像
    local modules_size
    modules_size="$(du -s "$tmp_modules" | cut -d $'\t' -f 1)"
    qemu-img create -f qcow2 "$tmp_module_disk" "$((modules_size*5))K"
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all
    local nbd_device
    nbd_device="$("$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" connect "$tmp_module_disk")"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo mkfs.ext4 -F -O ^has_journal "$nbd_device" >/dev/null

    # 复制模块到磁盘镜像
    local tmp_modules_mnt
    tmp_modules_mnt="$(mktemp -d /tmp/qemu_vm_tmp_mnt_XXXXXXX)"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_systemd_run_sudo bash -c "
      mount -t ext4 '$nbd_device' '$tmp_modules_mnt'
      cp -r '$tmp_modules/modules/'* '$tmp_modules_mnt'
      umount '$tmp_modules_mnt'
      exit
    "
    rm -rf "$tmp_modules_mnt"
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "$nbd_device"

    # 磁盘镜像生效
    mv "$tmp_module_disk" "$dist/kernel-modules.ext4.qcow2"
  fi

  # 清理临时的模块目录
  rm -rf "$tmp_modules"
}

cmd_scheme(){
  printf '
'
}

cmd_check_scheme() {
  if [ ! -f "$SCHEME" ]; then
    echo "invalid SCHEME environment: $SCHEME" >&2
    return 1
  fi

  # Inject the absolute directory of the current scheme file.
  # This must happen before any scheme field is expanded via eval.
  # Always override user-provided values to avoid inconsistent behavior.
  SCHEMEDIR="$(dirname "$(readlink -f "$SCHEME")")"
  export SCHEMEDIR
  # Compatibility alias (less preferred name)
  SCHEME_DIR="$SCHEMEDIR"
  export SCHEME_DIR
}

cmd_mkfs() {
  # 格式化分区
  # $1 device
  # $2 fs type
  # $3 fs label
  local device="$1"
  local fs_type="$2"
  local fs_label="$3"
  case "$fs_type" in
    "raw")
      wipefs -af "$device" >/dev/null
      ;;
    "ext4")
      if [ "$fs_label" ]; then
        mkfs.ext4 -F -O ^has_journal -L "$fs_label" "$device" >/dev/null
      else
        mkfs.ext4 -F -O ^has_journal "$device" >/dev/null
      fi
      ;;
    "vfat")
      if [ "$fs_label" ]; then
        mkfs.vfat -n "$fs_label" "$device" >/dev/null
      else
        mkfs.vfat "$device" >/dev/null
      fi
      ;;
    *)
      echo "Unsupported fs_type: $fs_type" >&2
  esac
}

cmd_fsck0() {
  # 检查并修复分区的文件系统错误
  # $1 device
  # $2 fs type
  local device="$1"
  local fs_type="$2"
  case "$fs_type" in
    "ext4")
      echo "execute: fsck -a -T -t ext4 "$device""
      fsck -a -T -t ext4 "$device" || true
      ;;
    "vfat")
      echo "execute: fsck -a -T -t vfat "$device""
      fsck -a -T -t vfat "$device" || true
      ;;
    *)
      echo "Unsupported fs_type: $fs_type" >&2
  esac
}

# Ensure VM instance disks exist under vm_dir.
#
# - System disks: create qcow2 overlays backed by base disks under VM_PATH.
# - Data disks: create new qcow2 disks and partition/mkfs according to scheme.
#
# This is used by both cmd_run and cmd_edit so that `edit` works even before the first `run`.
ensure_vm_instance_disks_exist() {
  # $1 vm_dir
  # $2 VM_PATH
  # $3 scheme_json
  # $4 disk_id_list var name
  # $5 disk_size_list var name
  # $6 disk_system_list var name
  local vm_dir="$1"
  local VM_PATH="$2"
  local scheme_json="$3"
  local disk_id_list_name="$4"
  local disk_size_list_name="$5"
  local disk_system_list_name="$6"

  # Bash nameref for arrays (requires bash 4.3+).
  # Use different local names to avoid self-referential namerefs.
  # shellcheck disable=SC2178
  local -n _disk_id_list="$disk_id_list_name"
  # shellcheck disable=SC2178
  local -n _disk_size_list="$disk_size_list_name"
  # shellcheck disable=SC2178
  local -n _disk_system_list="$disk_system_list_name"

  local i j line
  for ((i = 0; i < ${#_disk_id_list[@]}; i++)); do
    # Skip disks with null size (external or disabled).
    if [ "${_disk_size_list[$i]}" == "null" ]; then
      continue
    fi

    local disk_path="$vm_dir/disk-${_disk_id_list[$i]}.qcow2"
    if [ -f "$disk_path" ]; then
      continue
    fi

    if [ "${_disk_system_list[$i]}" == "true" ]; then
      # System disk overlay
      local base_disk="$VM_PATH/disk-${_disk_id_list[$i]}.qcow2"
      if [ ! -f "$base_disk" ]; then
        echo "missing base system disk: $base_disk" >&2
        echo "hint: run 'qvmm build' first" >&2
        return 1
      fi
      echo "build snapshot: $disk_path"
      qemu-img create -f qcow2 -b "$base_disk" -F qcow2 "$disk_path"
    else
      # Data disk
      echo "build: $disk_path"
      qemu-img create -f qcow2 "$disk_path" "${_disk_size_list[$i]}"

      # From scheme read partitions; if not defined, leave disk unpartitioned.
      local partition_fs_type_list=()
      while IFS='' read -r line; do
        partition_fs_type_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].fs_type" <<< "$scheme_json" 2>/dev/null || true)

      if [ "${#partition_fs_type_list[@]}" != "0" ]; then
        if [ "${#partition_fs_type_list[@]}" -gt 4 ]; then
          echo "mbr分区表无法大于4个主分区" >&2
          return 1
        fi

        local partition_fs_label_list=()
        while IFS='' read -r line; do
          partition_fs_label_list+=("$line")
        done < <(jq -r ".disks[$i].partitions[].fs_label" <<< "$scheme_json" 2>/dev/null || true)

        local partition_size_list=()
        while IFS='' read -r line; do
          partition_size_list+=("$line")
        done < <(jq -r ".disks[$i].partitions[].size" <<< "$scheme_json")

        # Partition + mkfs via nbd.
        "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all
        local nbd_device
        nbd_device="$("$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" connect "$disk_path")"

        local fdisk_cmd
        fdisk_cmd='o\n'  # 创建 mbr 分区表
        for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
          fdisk_cmd="${fdisk_cmd}n\\np\\n\\n\\n"  # 新分区（主分区/默认号/默认起始扇区）
          local size="${partition_size_list[$j]}"
          if [ "$size" == "full" ]; then
            fdisk_cmd="${fdisk_cmd}\\n"
          else
            fdisk_cmd="${fdisk_cmd}+${size}\\n"
          fi
        done
        fdisk_cmd="${fdisk_cmd}w\\n"
        # shellcheck disable=SC2059
        printf "$fdisk_cmd" | "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo_i fdisk "$nbd_device" >/dev/null

        for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
          if [ "${partition_fs_label_list[$j]}" != "null" ] && [ "${partition_fs_label_list[$j]}" != "" ]; then
            "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo "$0" mkfs "${nbd_device}p$((j+1))" "${partition_fs_type_list[$j]}" "${partition_fs_label_list[$j]}"
          else
            "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo "$0" mkfs "${nbd_device}p$((j+1))" "${partition_fs_type_list[$j]}" ""
          fi
        done

        "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "$nbd_device"
      fi
    fi
  done
}

cmd_restore() {
  # 还原系统磁盘

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 调整系统磁盘镜像
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"
  local VM_UEFI
  VM_UEFI="$(jq -r '.uefi' <<< "$scheme_json")"
  local VM_CUSTOM_BOOT
  VM_CUSTOM_BOOT="$(jq -r '.custom_boot' <<< "$scheme_json")"

  # 确保没有运行的机器
  get_status "$VM_PATH" "$VM_UUID"
  local running_list=()
  local name
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      running_list+=("$name")
    fi
  done
  if [ "${#running_list[@]}" != "0" ]; then
    echo "following machines are running. please stop or kill them first:"
    for name in "${running_list[@]}"; do
      printf '  %s\n' "$name"
    done
    return 1
  fi

  # 从方案读取到所有磁盘配置
  local line
    local disk_id_list=()
    while IFS='' read -r line; do
      disk_id_list+=("$line")
    done < <(jq -r '.disks[].id' <<< "$scheme_json")

    local disk_system_list=()
    while IFS='' read -r line; do
      disk_system_list+=("$line")
    done < <(jq -r '.disks[].system' <<< "$scheme_json")

  mkdir -p "$VM_PATH"

  # 删除所有虚拟机的内核模块磁盘的快照
  if [ "$VM_CUSTOM_BOOT" != "true" ] && [ "$VM_UEFI" != "true" ]; then
    find "$VM_PATH/" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/kernel-modules.ext4.qcow2" \;
  fi

  # 删除所有系统磁盘的快照
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" == "true" ]; then
      find "$VM_PATH/" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/disk-${disk_id_list[$i]}.qcow2" \;
    fi
  done

  # 清理所有的 nbd 设备
  "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all
}

cmd_modify() {
  # 调整系统磁盘
  # $1 command
  local command="$1"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_NAME
  VM_NAME="$(jq -r '.name' <<< "$scheme_json")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"
  local VM_UEFI
  VM_UEFI="$(jq -r '.uefi' <<< "$scheme_json")"
  local VM_CUSTOM_BOOT
  VM_CUSTOM_BOOT="$(jq -r '.custom_boot' <<< "$scheme_json")"

  # 确保没有运行的机器
  get_status "$VM_PATH" "$VM_UUID"
  local running_list=()
  local name
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      running_list+=("$name")
    fi
  done
  if [ "${#running_list[@]}" != "0" ]; then
    echo "following machines are running. please stop or kill them first:"
    for name in "${running_list[@]}"; do
      printf '  %s\n' "$name"
    done
    return 1
  fi

  # 从方案读取到所有磁盘配置
  local line
    local disk_id_list=()
    while IFS='' read -r line; do
      disk_id_list+=("$line")
    done < <(jq -r '.disks[].id' <<< "$scheme_json")

    local disk_size_list=()
    while IFS='' read -r line; do
      disk_size_list+=("$line")
    done < <(jq -r '.disks[].size' <<< "$scheme_json")

    local disk_system_list=()
    while IFS='' read -r line; do
      disk_system_list+=("$line")
    done < <(jq -r '.disks[].system' <<< "$scheme_json")

  mkdir -p "$VM_PATH"

  # 删除所有虚拟机的内核模块磁盘的快照
  if [ "$VM_CUSTOM_BOOT" != "true" ] && [ "$VM_UEFI" != "true" ]; then
    find "$VM_PATH/" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/kernel-modules.ext4.qcow2" \;
  fi

  # 删除所有系统磁盘的快照
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" == "true" ]; then
      find "$VM_PATH/" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/disk-${disk_id_list[$i]}.qcow2" \;
    fi
  done

  # 清理所有的 nbd 设备
  "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all

  # 绑定磁盘到系统 nbd 设备
  local nbd_device_list=()   # 每个元素类似 /dev/nbd0 的格式
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi
    local disk_path="$VM_PATH/disk-${disk_id_list[$i]}.qcow2"
    nbd_device_list+=("$("$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" connect "$disk_path")")
  done

  # 读取所有磁盘的挂载点
  local work_dir
  work_dir="/tmp/qemu_vm.$VM_NAME-$(date '+%F-%H-%M-%S-%N')"
  local ROOTFS="$work_dir/rootfs"
  declare -A mount_points_map
  local mount_point_keys=''
  local partition_fs_type_list partition_size_list partition_mount_point_list
  local nbd_device_index=0
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi

    nbd_device="${nbd_device_list[$nbd_device_index]}"

    # 从方案读取到所有的分区配置
      local partition_fs_type_list=()
      while IFS='' read -r line; do
        partition_fs_type_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].fs_type" <<< "$scheme_json")

      local partition_size_list=()
      while IFS='' read -r line; do
        partition_size_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].size" <<< "$scheme_json")

      local partition_mount_point_list=()
      while IFS='' read -r line; do
        partition_mount_point_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].mount_point" <<< "$scheme_json")

    # 记录挂载分区
    for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
      [ "${partition_mount_point_list[$j]}" ] || continue
      [ "${partition_mount_point_list[$j]}" != "null" ] || continue
      mount_point_keys="${mount_point_keys}${ROOTFS}${partition_mount_point_list[$j]}
"
      mount_points_map["${ROOTFS}${partition_mount_point_list[$j]}"]="${nbd_device}p$((j+1))"
    done
  done

  # 排序挂载分区
  local mount_point
  while read -r mount_point; do
    [ "$mount_point" ] || continue
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo mkdir -p "$mount_point"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_systemd_run_sudo mount "${mount_points_map[$mount_point]}" "$mount_point"
  done < <(echo "$mount_point_keys" | sort -u)

  # 开始调整
  eval "command_str=\"$command\""
  # shellcheck disable=SC2154
  echo "modify rootfs: $command_str"
  "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo bash -c "$command_str"

  # 解绑虚拟磁盘
  for ((i = ${#nbd_device_list[@]} - 1; i >= 0; i--)); do
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}" >/dev/null || \
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}"
  done
}

cmd_fsck() {
  # 检查并修复所有文件系统错误
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
    echo "virtual machine is already running: $name" >&2
    return 1
  fi

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 从方案读取到所有磁盘配置
  local line
    local disk_id_list=()
    while IFS='' read -r line; do
      disk_id_list+=("$line")
    done < <(jq -r '.disks[].id' <<< "$scheme_json")

    local disk_size_list=()
    while IFS='' read -r line; do
      disk_size_list+=("$line")
    done < <(jq -r '.disks[].size' <<< "$scheme_json")

    local disk_system_list=()
    while IFS='' read -r line; do
      disk_system_list+=("$line")
    done < <(jq -r '.disks[].system' <<< "$scheme_json")

  mkdir -p "$VM_PATH"

  # 清理所有的 nbd 设备
  "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all

  # 绑定所有快照磁盘到系统 nbd 设备
  local nbd_device_list=()   # 每个元素类似 /dev/nbd0 的格式
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi
    local disk_path="$vm_dir/disk-${disk_id_list[$i]}.qcow2"
    if [ ! -f "$disk_path" ]; then
      continue
    fi
    nbd_device_list+=("$("$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" connect "$disk_path")")
  done

  # 检查所有分区
  local nbd_device fs_type
  local i j
  for ((i = 0; i < ${#nbd_device_list[@]}; i++)); do
    local elems=()
    while read -r nbd_device fs_type; do
      elems+=("$nbd_device" "$fs_type")
    done < <(lsblk "${nbd_device_list["$i"]}" -JOb | jq -r '.blockdevices[].children[] | "\(.path) \(.fstype)"' 2>/dev/null)
    for ((j = 0; j < ${#elems[@]}; j+=2)); do
      "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo_it "$0" fsck0 "${elems["$j"]}" "${elems["$((j+1))"]}"
      printf '\n'
    done
  done

  # 解绑虚拟磁盘
  for ((i = ${#nbd_device_list[@]} - 1; i >= 0; i--)); do
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}" >/dev/null || \
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}"
  done
}

cmd_edit() {
  # 编辑分区文件系统
  local help_msg="Usage: $0 run [options] <name> [kernel argument]
edit a virtual machine's file system.

       -i              interactive mode.
       -h              help.
"
  local OPTARG OPTIND
  local interactive_mode
  while getopts ":ih" opt; do
    case "${opt}" in
      i)
        interactive_mode=1
        ;;
      h)
        echo "$help_msg" >&2
        return
        ;;
      \?)
        echo "$help_msg" >&2
        return 1
        ;;
    esac
  done
  shift $((OPTIND -1))

  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_NAME
  VM_NAME="$(jq -r '.name' <<< "$scheme_json")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
    echo "virtual machine is already running: $name" >&2
    return 1
  fi

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 从方案读取到所有磁盘配置
  local line
    local disk_id_list=()
    while IFS='' read -r line; do
      disk_id_list+=("$line")
    done < <(jq -r '.disks[].id' <<< "$scheme_json")

    local disk_size_list=()
    while IFS='' read -r line; do
      disk_size_list+=("$line")
    done < <(jq -r '.disks[].size' <<< "$scheme_json")

    local disk_system_list=()
    while IFS='' read -r line; do
      disk_system_list+=("$line")
    done < <(jq -r '.disks[].system' <<< "$scheme_json")

  mkdir -p "$VM_PATH"

  # 清理所有的 nbd 设备
  "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all

  # Ensure instance disks exist (so `edit` works before the first `run`).
  ensure_vm_instance_disks_exist "$vm_dir" "$VM_PATH" "$scheme_json" disk_id_list disk_size_list disk_system_list

  # 绑定所有快照磁盘到系统 nbd 设备
  echo "binding all disks to nbd devices ..."
  local nbd_device_list=()   # 每个元素类似 /dev/nbd0 的格式
  declare -A nbd_device_map  # disk_id -> /dev/nbdX
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi
    local disk_path="$vm_dir/disk-${disk_id_list[$i]}.qcow2"
    if [ ! -f "$disk_path" ]; then
      continue
    fi
    local nbd_device
    nbd_device="$("$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" connect "$disk_path")"
    nbd_device_list+=("$nbd_device")
    nbd_device_map["${disk_id_list[$i]}"]="$nbd_device"
  done

  if [ "${#nbd_device_list[@]}" == "0" ]; then
    echo "no instance disks found to mount in: $vm_dir" >&2
    return 1
  fi

  # 读取所有磁盘的挂载点
  echo "reading mount points of all disks ..."
  local work_dir
  work_dir="/tmp/qemu_vm.${VM_NAME}.${name}-$(date '+%F-%H-%M-%S-%N')"
  local ROOTFS="$work_dir/rootfs"
  declare -A mount_points_map
  local mount_point_keys=''
  local partition_fs_type_list partition_size_list partition_mount_point_list
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi

    nbd_device="${nbd_device_map["${disk_id_list[$i]}"]}"
    if [ ! "$nbd_device" ]; then
      echo "missing nbd device for disk id: ${disk_id_list[$i]}" >&2
      return 1
    fi

    # 从方案读取到所有的分区配置
      local partition_fs_type_list=()
      while IFS='' read -r line; do
        partition_fs_type_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].fs_type" <<< "$scheme_json")

      local partition_size_list=()
      while IFS='' read -r line; do
        partition_size_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].size" <<< "$scheme_json")

      local partition_mount_point_list=()
      while IFS='' read -r line; do
        partition_mount_point_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].mount_point" <<< "$scheme_json")

    # 记录挂载分区
    for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
      [ "${partition_mount_point_list[$j]}" ] || continue
      [ "${partition_mount_point_list[$j]}" != "null" ] || continue
      mount_point_keys="${mount_point_keys}${ROOTFS}${partition_mount_point_list[$j]}
"
      mount_points_map["${ROOTFS}${partition_mount_point_list[$j]}"]="${nbd_device}p$((j+1))"
    done
  done

  # 排序挂载分区
  echo "mounting ..."
  local mount_point
  while read -r mount_point; do
    [ "$mount_point" ] || continue
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo mkdir -p "$mount_point"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_systemd_run_sudo mount "${mount_points_map[$mount_point]}" "$mount_point"
  done < <(echo "$mount_point_keys" | sort -u)

  if [ "$interactive_mode" == "1" ]; then
    (
      echo "All virtual disks have been successfully mounted."
      echo "  current directory is the root directory of the virtual machine,"
      echo "  please execute 'exit' after completing your edits."
      cd "$ROOTFS"
      "$SHELL"
    )
  else
    # 开始调整
    local command
    command="$(cat)"
    eval "command_str=\"$command\""
    # shellcheck disable=SC2154
    echo "edit rootfs: $command_str"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo bash -c "$command_str"
  fi

  # 解绑虚拟磁盘
  echo "umounting ..."
  for ((i = ${#nbd_device_list[@]} - 1; i >= 0; i--)); do
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}" >/dev/null || \
    "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}"
  done
  echo "edit success."
}

cmd_kbuild() {
  # $@ 额外 docker build 参数

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_KERNEL_ID
  VM_KERNEL_ID="$(jq -r '.kernel' <<< "$scheme_json")"
  local VM_UEFI
  VM_UEFI="$(jq -r '.uefi' <<< "$scheme_json")"
  local VM_CUSTOM_BOOT
  VM_CUSTOM_BOOT="$(jq -r '.custom_boot' <<< "$scheme_json")"

  if [ "$VM_CUSTOM_BOOT" == "true" ] || [ "$VM_UEFI" == "true" ]; then
    echo "not support" >&2
  fi

  # 建立 kernel 和 initramfs
  cmd_kernel_make "$VM_PATH" "$VM_KERNEL_ID" "$@"
}

cmd_build() {
  # 构建磁盘镜像
  # $1 script
  # $@ 额外 docker build 参数
  local SCRIPT="$1"
  shift 1 || true

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_NAME
  VM_NAME="$(jq -r '.name' <<< "$scheme_json")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"
  local VM_BOOT
  VM_BOOT="$(jq -r '.boot' <<< "$scheme_json")"
  local VM_BOOTLOADER
  VM_BOOTLOADER="$(jq -r '.bootloader' <<< "$scheme_json")"
  local VM_KERNEL
  VM_KERNEL="$(jq -r '.kernel' <<< "$scheme_json")"
  local VM_APPEND
  VM_APPEND="$(jq -r '.append' <<< "$scheme_json")"
  local VM_FSTAB
  VM_FSTAB="$(jq -r '.fstab' <<< "$scheme_json")"
  [ "$VM_FSTAB" != "null" ] || VM_FSTAB="true"
  local VM_SSH
  VM_SSH="$(jq -r '.ssh' <<< "$scheme_json")"
  [ "$VM_SSH" != "null" ] || VM_SSH="true"
  local VM_INSTALLER
  VM_INSTALLER="$(jq -r '.installer' <<< "$scheme_json")"
  local VM_DOCKER
  VM_DOCKER="$(jq -r '.docker' <<< "$scheme_json")"
  local VM_CONFIG
  VM_CONFIG="$(jq -r '.config' <<< "$scheme_json")"
  local VM_VIRTIOFS
  VM_VIRTIOFS="$(jq -r '.virtiofs' <<< "$scheme_json")"

  # 读取 volume
  local VM_VOLUME
  VM_VOLUME="$(jq -r '.volume' <<< "$scheme_json")"
  declare -A VM_VOLUME_MAP
  if [ "$VM_VOLUME" == "null" ]; then
    VM_VOLUME="{}"
  fi
  eval "$(jq -r '. | to_entries | map("VM_VOLUME_MAP[\"\(.key)\"]=\"\(.value)\"") | .[]' <<< "$VM_VOLUME")"
  local VM_VOLUME_SOURCE VM_VOLUME_TARGET
  VM_VOLUME_SOURCE=()
  VM_VOLUME_TARGET=()
  local source
  for source in "${!VM_VOLUME_MAP[@]}"; do
    VM_VOLUME_SOURCE+=("$source")
    VM_VOLUME_TARGET+=("${VM_VOLUME_MAP["$source"]}")
  done

  # 提前 docker build
  local VM_DOCKER_FILE VM_DOCKER_TAG VM_DOCKER_CONTEXT VM_DOCKER_USE_TAG
  if [ "$VM_DOCKER" != "null" ]; then
    eval "VM_DOCKER_FILE=\"$(jq -r '.docker.file' <<< "$scheme_json")\""
    VM_DOCKER_TAG="$(jq -r '.docker.tag' <<< "$scheme_json")"
    eval "VM_DOCKER_CONTEXT=\"$(jq -r '.docker.context' <<< "$scheme_json")\""
    eval "VM_DOCKER_USE_TAG=\"$(jq -r '.docker.use_tag' <<< "$scheme_json")\""

    # 确定 tag
    local docker_build_args=()
    if [ "$VM_DOCKER_TAG" == "null" ]; then
      echo "no .docker.tag specified in scheme" >&2
      return 1
    fi
    docker_build_args+=("-t" "$VM_DOCKER_TAG")

    # 确定 docker build 的输入
    local stdin_file=
    if [ "$VM_DOCKER_CONTEXT" == "null" ]; then
      if [ "$VM_DOCKER_FILE" == "null" ]; then
        if [ "$VM_DOCKER_USE_TAG" != "true" ]; then
          echo "both .docker.file and .docker.context is not specified in scheme" >&2
          return 1
        fi
      else
        if [ "$VM_DOCKER_FILE" != "-" ]; then
          stdin_file="$VM_DOCKER_FILE"
        fi
        docker_build_args+=("-")
      fi
    else
      if [ "$VM_DOCKER_FILE" != "null" ]; then
        docker_build_args+=("-f" "$VM_DOCKER_FILE")
      fi
      docker_build_args+=("$VM_DOCKER_CONTEXT")
    fi

    # 开始构建
    if [ "$VM_DOCKER_USE_TAG" != "true" ] || ! docker image inspect "$VM_DOCKER_TAG" > /dev/null; then
      if [ "$stdin_file" ]; then
        docker image build "${docker_build_args[@]}" < "$stdin_file"
      else
        docker image build "${docker_build_args[@]}"
      fi
    fi
  fi

  # 确保没有运行的机器
  get_status "$VM_PATH" "$VM_UUID"
  local running_list=()
  local name
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      running_list+=("$name")
    fi
  done
  if [ "${#running_list[@]}" != "0" ]; then
    echo "following machines are running. please stop or kill them first:"
    for name in "${running_list[@]}"; do
      printf '  %s\n' "$name"
    done
    return 1
  fi

  mkdir -p "$VM_PATH"

  if [ "$VM_BOOT" == "kernel" ]; then
    # 删除所有虚拟机的内核模块磁盘的快照
    find "$VM_PATH/" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/kernel-modules.ext4.qcow2" \;

    # 建立 kernel 和 initramfs
    cmd_kernel_make "$VM_PATH" "$VM_KERNEL" "$@"
  fi

  # 从方案读取到所有磁盘配置
  local line
    local disk_id_list=()
    while IFS='' read -r line; do
      disk_id_list+=("$line")
    done < <(jq -r '.disks[].id' <<< "$scheme_json")

    local disk_size_list=()
    while IFS='' read -r line; do
      disk_size_list+=("$line")
    done < <(jq -r '.disks[].size' <<< "$scheme_json")

    local disk_system_list=()
    while IFS='' read -r line; do
      disk_system_list+=("$line")
    done < <(jq -r '.disks[].system' <<< "$scheme_json")

  # 清理所有的 nbd 设备
  "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all

  # 创建所有系统临时虚拟磁盘
  local i j k
  local tmp_disk_dir
  tmp_disk_dir="$(mktemp -d /tmp/qemu_vm_disks_XXXXXXXX)"
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi

    # 检查尺寸
    if [ "${disk_size_list[$i]}" == "null" ]; then
      if [ ! -f "$VM_PATH/disk-${disk_id_list[$i]}.qcow2" ]; then
        echo "no size set and no such disk: $VM_PATH/disk-${disk_id_list[$i]}.qcow2" >&2
        return 1
      fi
      continue
    fi

    # 创建磁盘
    local tmp_disk_path="$tmp_disk_dir/disk-${disk_id_list[$i]}.qcow2"
    echo "build: $tmp_disk_path"
    qemu-img create -f qcow2 "$tmp_disk_path" "${disk_size_list[$i]}"
  done

  # 绑定磁盘到系统 nbd 设备
  local nbd_device_list=()   # 每个元素类似 /dev/nbd0 的格式
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi
    local tmp_disk_path="$tmp_disk_dir/disk-${disk_id_list[$i]}.qcow2"
    nbd_device_list+=("$("$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" connect "$tmp_disk_path")")
  done

  # 确定引导盘设备
  local BOOT_DEVICE="${nbd_device_list[0]}"

  # 对所有磁盘进行分区，并格式化，读取挂载点
  local work_dir="/tmp/qemu_vm.$VM_NAME"
  local ROOTFS="$work_dir/rootfs"
  local boot_device boot_mnt
  declare -A mount_points_map
  local mount_point_keys=''
  local partition_fs_type_list partition_size_list partition_mount_point_list
  local nbd_device_index=0
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi

    nbd_device="${nbd_device_list[$nbd_device_index]}"

    # 从方案读取到所有的分区配置
      local partition_fs_type_list=()
      while IFS='' read -r line; do
        partition_fs_type_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].fs_type" <<< "$scheme_json")

      if [ "${#partition_fs_type_list[@]}" -gt 4 ]; then
        echo "mbr分区表无法大于4个主分区" >&2
        return 1
      fi

      local partition_fs_label_list=()
      while IFS='' read -r line; do
        partition_fs_label_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].fs_label" <<< "$scheme_json")

      local partition_size_list=()
      while IFS='' read -r line; do
        partition_size_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].size" <<< "$scheme_json")

      local partition_mount_point_list=()
      while IFS='' read -r line; do
        if [ "$line" == "/boot" ]; then
          if [ "$VM_CUSTOM_BOOT" != "true" ] && [ "$VM_UEFI" == "true" ]; then
            echo "/boot is not allowed to mount" >&2
            return 1
          fi
        fi
        partition_mount_point_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].mount_point" <<< "$scheme_json")

    # 对所有磁盘分区
    local fdisk_cmd
    fdisk_cmd='o\n'  # 创建 mbr 分区表
    for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
      fdisk_cmd="${fdisk_cmd}n\\np\\n\\n\\n"  # 创建新分区（选择主分区、默认分区号、默认第一个扇区）
      local size="${partition_size_list[$j]}"
      if [ "$size" == "full" ]; then
        fdisk_cmd="${fdisk_cmd}\\n"  # 默认大小
      else
        fdisk_cmd="${fdisk_cmd}+${size}\\n"  # 指定大小
      fi
    done
    fdisk_cmd="${fdisk_cmd}w\\n"  # 将改动实际写入到磁盘并退出
    # shellcheck disable=SC2059
    printf "$fdisk_cmd" | "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo_i fdisk "${nbd_device}" >/dev/null

    # 格式化分区
    for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
      if [ "${partition_fs_label_list[$j]}" != "null" ]; then
        "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo "$0" mkfs "${nbd_device}p$((j+1))" "${partition_fs_type_list[$j]}" "${partition_fs_label_list[$j]}"
      else
        "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo "$0" mkfs "${nbd_device}p$((j+1))" "${partition_fs_type_list[$j]}" ""
      fi
    done

    # 记录挂载分区
    for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
      [ "${partition_mount_point_list[$j]}" ] || continue
      [ "${partition_mount_point_list[$j]}" != "null" ] || continue
      mount_point_keys="${mount_point_keys}${ROOTFS}${partition_mount_point_list[$j]}
"
      mount_points_map["${ROOTFS}${partition_mount_point_list[$j]}"]="${nbd_device}p$((j+1))"
    done

    # 获取引导分区（或 esp 分区）
    if [ "$VM_BOOT" == "legacy" ]; then
      if [ "$i" == "0" ]; then
        boot_device="$nbd_device"
        boot_mnt="${partition_mount_point_list[0]}"
      fi
    elif [ "$VM_BOOT" == "uefi" ]; then
      if [ "$i" == "0" ]; then
        if [ ! "$boot_mnt" ]; then
          for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
            if [ "${partition_fs_type_list[$j]}" == "vfat" ]; then
              boot_mnt="${partition_mount_point_list[$j]}"
              break
            fi
          done
        fi
      fi
    fi

    nbd_device_index=$((nbd_device_index+1))
  done

  # 排序挂载分区
  local mount_point
  while read -r mount_point; do
    [ "$mount_point" ] || continue
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo mkdir -p "$mount_point"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_systemd_run_sudo mount "${mount_points_map[$mount_point]}" "$mount_point"
  done < <(echo "$mount_point_keys" | sort -u)

  if [ "$VM_FSTAB" == "true" ]; then
    # 生成 fstab 配置
    local fstab_str
    if [ "$VM_BOOT" == "kernel" ]; then
      fstab_str='/dev/sda /lib/modules ext4 rw,relatime 0 2
'
    else
      fstab_str=''
    fi
    for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
      # 从方案读取到所有的分区配置
        local partition_fs_type_list=()
        while IFS='' read -r line; do
          partition_fs_type_list+=("$line")
        done < <(jq -r ".disks[$i].partitions[].fs_type" <<< "$scheme_json")
        local partition_mount_point_list=()
        while IFS='' read -r line; do
          partition_mount_point_list+=("$line")
        done < <(jq -r ".disks[$i].partitions[].mount_point" <<< "$scheme_json")

      # 开始生成 fstab
      for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
        local fstype="${partition_fs_type_list[$j]}"
        local mount_point="${partition_mount_point_list[$j]}"
        if [ "$mount_point" == "/" ]; then
          # shellcheck disable=SC2059
          fstab_str="${fstab_str}/dev/vd$(printf "\\$(printf '%03o' $((97+i)))")$((j+1)) $mount_point $fstype rw,relatime 0 1
"
        else
          # shellcheck disable=SC2059
          fstab_str="${fstab_str}/dev/vd$(printf "\\$(printf '%03o' $((97+i)))")$((j+1)) $mount_point $fstype rw,relatime 0 2
"
        fi
      done
    done
    local id
    for ((i = 0; i < ${#VM_VOLUME_SOURCE[@]}; i++)); do
      id="id_$(printf '%s' "${VM_VOLUME_SOURCE[$i]}" | md5sum | cut -c-24)"

      # 对 volume 挂载
      if [ "$VM_VIRTIOFS" == "true" ]; then
        fstab_str="${fstab_str}${id} ${VM_VOLUME_TARGET[$i]} virtiofs rw 0 0
"
      else
        fstab_str="${fstab_str}${id} ${VM_VOLUME_TARGET[$i]} 9p trans=virtio,msize=10485760,access=0 0 0
"
      fi
    done
  fi

  # 安装 rootfs
  QVMM_PATH="$SHELLDIR"
  if [ "$VM_DOCKER" != "null" ]; then
    # 从镜像中复制出所有文件
    local container
    container="tmp_container_$(date '+%F-%H-%M-%S-%N')"
    docker container create --name "$container" "$VM_DOCKER_TAG" ''
    docker container export "$container" | "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo_i tar xf - -C "${ROOTFS}"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo rm -f "${ROOTFS}/.dockerenv"
    printf 'localhost\n' | "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo_i install -Dm644 /dev/stdin "${ROOTFS}/etc/hostname"
    local resolv_override="${ROOTFS}/etc/resolv.conf.override"
    if [ -e "$resolv_override" ] || [ -h "$resolv_override" ]; then
      "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo mv "$resolv_override" "${ROOTFS}/etc/resolv.conf"
    fi
    docker container rm "$container"
  fi
  local installer_str
  if [ "$VM_INSTALLER" != "null" ]; then
    eval installer_str=\"$VM_INSTALLER\"
    echo "install rootfs: $installer_str"
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo bash -c "$installer_str"

    # 检查 init 程序
    if [ "$VM_CUSTOM_BOOT" != "true" ]; then
      if [ ! -x "${ROOTFS}/sbin/init" ] && [ ! -h "${ROOTFS}/sbin/init" ] && [ ! -x "${ROOTFS}/init" ]; then
        echo "Warnning: no init file in rootfs. please check installer script." >&2
        # "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all
        # return 1
      fi
    fi
  fi

  # 安装引导
  if [ "$VM_BOOT" != "kernel" ]; then
    if [ "$VM_KERNEL" != "null" ] && [ "$VM_KERNEL" != "rootfs" ]; then
      # 安装内核、内核模块
      "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo rm -rf "${ROOTFS}/lib/modules"
      "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo "$SHELLDIR/libexec/qvmm/boot.sh" build "$VM_KERNEL" qemu "${ROOTFS}/boot/vmlinuz" "${ROOTFS}/boot/initramfs.img" "${ROOTFS}/lib/modules" "$@"
    fi

    # 获取根分区的 uuid （供引导器使用）
    local rootfs_uuid
    if [ "$VM_BOOTLOADER" != "null" ]; then
      local rootfs_s="${ROOTFS//\//\\\/}"
      local rootfs_device
      rootfs_device="$(mount | sed -nE "/.* on $rootfs_s /{s/(.*) on $rootfs_s .*/\\1/g;p}" | tail -1)"
      if [ "$rootfs_device" ]; then
        rootfs_uuid="$(lsblk "${rootfs_device}" -n -o UUID)"
      fi
    fi

    if [ "$VM_BOOTLOADER" == "grub" ]; then
      # 安装 grub 引导
      if [ "$VM_BOOT" == "legacy" ]; then
        "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo "$SHELLDIR/libexec/qvmm/grub.sh" install_legacy "${ROOTFS}${boot_mnt}" "${boot_device}"
      else
        "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo "$SHELLDIR/libexec/qvmm/grub.sh" install_uefi "${ROOTFS}${boot_mnt}" "${ROOTFS}${boot_mnt}"
      fi

      if [ "$VM_KERNEL" != "null" ] || [ "$VM_KERNEL" == "rootfs" ] && [ "$rootfs_uuid" ]; then
        # 生成 grub 配置
        "$SHELLDIR/libexec/qvmm/grub.sh" gen_config \
          "search --no-floppy --fs-uuid --set=root ${rootfs_uuid}" \
          "/boot/vmlinuz" "/boot/initramfs.img" \
          "$VM_NAME" \
          "root=UUID=$rootfs_uuid $VM_APPEND" | \
          "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo_i install -Dm644 /dev/stdin "${ROOTFS}${boot_mnt}/grub/grub.cfg"
      fi
    fi
  fi

  # 写入 fstab
  if [ "$VM_FSTAB" == "true" ]; then
    # 创建 volume 所需挂载点
    for ((i = 0; i < ${#VM_VOLUME_TARGET[@]}; i++)); do
        "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo mkdir -p "${ROOTFS}${VM_VOLUME_TARGET[$i]}"
    done

    # 写入 fstab
      "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo_i install -Dm644 /dev/stdin "${ROOTFS}/etc/fstab" <<< "$fstab_str"
  fi

  # 写入 ssh key
  if [ "$VM_CUSTOM_SSH_KEY" != "true" ]; then
    # 写入 ssh authorized_keys
    if [ ! -f "$VM_PATH/id_rsa" ] || [ ! -f "$VM_PATH/id_rsa.pub" ]; then
      ssh-keygen -t rsa -f "$VM_PATH/id_rsa" -N ''
    fi
    "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo install -Dm644 "$VM_PATH/id_rsa.pub" "${ROOTFS}/root/.ssh/authorized_keys"
  fi

  # 最终配置
  if [ "$VM_CONFIG" != "null" ]; then
    eval installer_str=\"$VM_CONFIG\"
    echo "configure rootfs: $installer_str"
      "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo bash -c "$installer_str"
  fi

  # 清理非系统磁盘对应的挂载点
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" == "true" ]; then
      continue
    fi

    # 从方案读取到分区的挂载点配置
    local partition_mount_point_list=()
    while IFS='' read -r line; do
      partition_mount_point_list+=("$line")
    done < <(jq -r ".disks[$i].partitions[].mount_point" <<< "$scheme_json")

    # 重置挂载点为空目录
    for ((j = 0; j < ${#partition_mount_point_list[@]}; j++)); do
        "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo rm -rf "${ROOTFS}${partition_mount_point_list[$j]}"
        "$SHELLDIR/libexec/qvmm/sudo.sh" docker_sudo mkdir -p "${ROOTFS}${partition_mount_point_list[$j]}"
    done
  done

  # 解绑虚拟磁盘
  for ((i = ${#nbd_device_list[@]} - 1; i >= 0; i--)); do
      "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}" >/dev/null || \
      "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}"
  done

  # 生效所有创建的虚拟磁盘
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi
    if [ "${disk_size_list[$i]}" == "null" ]; then
      continue
    fi

    # 删除所有虚拟机的快照
    find "$VM_PATH/" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/disk-${disk_id_list[$i]}.qcow2" \;

    # 生效磁盘
    local tmp_disk_path="$tmp_disk_dir/disk-${disk_id_list[$i]}.qcow2"
    local disk_path="$VM_PATH/disk-${disk_id_list[$i]}.qcow2"
    mv "$tmp_disk_path" "$disk_path"
  done
  rm -rf "$tmp_disk_dir"
}

cmd_sudo_ip() {
  docker run -it --rm --init --name root --net=host --privileged --cap-add=all -v /:/opt busybox:musl chroot /opt ip "$@"
}

parse_hostfwd() {
  local scheme_json="$1"

  local VM_HOSTFWD
  VM_HOSTFWD="$(jq -r '.hostfwd' <<< "$scheme_json")"
  declare -A VM_HOSTFWD_MAP
  if [ "$VM_HOSTFWD" == "null" ]; then
    VM_HOSTFWD='{}'
  fi

  # Ensure default ssh forwarding exists unless explicitly overridden.
  if ! jq -e '. | has("ssh")' >/dev/null <<< "$VM_HOSTFWD"; then
    VM_HOSTFWD="$(jq -c '. + {"ssh":":22"}' <<< "$VM_HOSTFWD")"
  fi

  VM_HOSTFWD_NAME=()
  VM_HOSTFWD_TARGET=()   # Raw scheme value (legacy "ip:port" or raw qemu hostfwd rule)
  VM_HOSTFWD_KIND=()     # legacy | raw
  VM_HOSTFWD_ENDPOINT=() # endpoint_key: "proto|guestaddr|guestport"

  # Use a non-whitespace separator so empty fields are preserved by `read`.
  local QVMM_FSEP=$'\x1f'

  # endpoint_key -> space-separated list of names
  declare -gA hostfwd_endpoint_to_names
  hostfwd_endpoint_to_names=()

  qvmm__hostfwd__parse_ip_port() {
    # Parse "addr:port" where addr may be empty or bracketed IPv6.
    # Outputs: "addr port" (addr may be empty)
    local s="$1"
    local addr="" port=""
    if [[ "$s" =~ ^\[.+\]:[0-9]+$ ]]; then
      addr="${s%:*}"
      port="${s##*:}"
    else
      port="${s##*:}"
      if [ "$port" == "$s" ]; then
        return 1
      fi
      addr="${s%:*}"
    fi
    [[ "$port" =~ ^[0-9]+$ ]] || return 1
    printf '%s%s%s\n' "$addr" "$QVMM_FSEP" "$port"
  }

  qvmm__hostfwd__parse_qemu_rule() {
    # Accept:
    #   hostfwd=tcp:... or tcp:... / udp:...
    # Grammar (QEMU slirp):
    #   <proto>:[<hostaddr>]:<hostport>-[<guestaddr>]:<guestport>
    # hostaddr/guestaddr may be empty. IPv6 address may be in [..].
    # Outputs: "proto hostport guestaddr guestport"
    local v="$1"
    v="${v#hostfwd=}"

    # No commas allowed; hostfwd rules are single items inside -netdev user,...
    if [[ "$v" == *","* ]]; then
      return 2
    fi

    local proto rest left right
    proto="${v%%:*}"
    rest="${v#*:}"
    if [ "$proto" != "tcp" ] && [ "$proto" != "udp" ]; then
      return 1
    fi
    if [ "$rest" == "$v" ]; then
      return 1
    fi
    left="${rest%%-*}"
    right="${rest#*-}"
    if [ "$right" == "$rest" ]; then
      return 1
    fi

    local hostaddr hostport guestaddr guestport

    # host part: <hostaddr>:<hostport> (hostaddr may be empty)
    if [[ "$left" =~ ^\[.+\]:[0-9]+$ ]]; then
      hostaddr="${left%:*}"
      hostport="${left##*:}"
    else
      hostport="${left##*:}"
      if [ "$hostport" == "$left" ]; then
        return 1
      fi
      hostaddr="${left%:*}"
    fi
    [[ "$hostport" =~ ^[0-9]+$ ]] || return 1

    # guest part: <guestaddr>:<guestport> (guestaddr may be empty)
    if [[ "$right" =~ ^\[.+\]:[0-9]+$ ]]; then
      guestaddr="${right%:*}"
      guestport="${right##*:}"
    else
      guestport="${right##*:}"
      if [ "$guestport" == "$right" ]; then
        return 1
      fi
      guestaddr="${right%:*}"
    fi
    [[ "$guestport" =~ ^[0-9]+$ ]] || return 1

    printf '%s%s%s%s%s%s%s\n' "$proto" "$QVMM_FSEP" "$hostport" "$QVMM_FSEP" "$guestaddr" "$QVMM_FSEP" "$guestport"
  }

  while IFS=$'\t' read -r k v; do
    VM_HOSTFWD_NAME+=("$k")
    VM_HOSTFWD_TARGET+=("$v")

    local kind proto hostport guestaddr guestport endpoint_key
    kind="legacy"
    proto="tcp"
    hostport=""
    guestaddr=""
    guestport=""

    if [[ "$v" == hostfwd=* || "$v" == tcp:* || "$v" == udp:* ]]; then
      kind="raw"
      if ! IFS="$QVMM_FSEP" read -r proto hostport guestaddr guestport < <(qvmm__hostfwd__parse_qemu_rule "$v"); then
        echo "invalid hostfwd rule for '$k': $v" >&2
        return 1
      fi
    else
      # Legacy: v is guest "ip:port" (addr may be empty or bracketed IPv6)
      if ! IFS="$QVMM_FSEP" read -r guestaddr guestport < <(qvmm__hostfwd__parse_ip_port "$v"); then
        echo "invalid hostfwd target for '$k' (expected ip:port): $v" >&2
        return 1
      fi
    fi

    # Use '*' to represent omitted guestaddr (":port") in endpoint_key.
    if [ -z "$guestaddr" ]; then
      guestaddr='*'
    fi

    endpoint_key="${proto}|${guestaddr}|${guestport}"
    VM_HOSTFWD_KIND+=("$kind")
    VM_HOSTFWD_ENDPOINT+=("$endpoint_key")

    if [ "${hostfwd_endpoint_to_names[$endpoint_key]+x}" ]; then
      hostfwd_endpoint_to_names[$endpoint_key]="${hostfwd_endpoint_to_names[$endpoint_key]} $k"
    else
      hostfwd_endpoint_to_names[$endpoint_key]="$k"
    fi
  done < <(jq -r '. | to_entries[] | "\(.key)\t\(.value)"' <<< "$VM_HOSTFWD")
}

# cmd_list() { extracted to src/qvmm/commands/basic.sh


cmd_call_ssh() {
  # 调用 ssh
  # $1 vm_path
  # $2 ssh_port
  # $3 cmd
  # $* other_args
  local vm_path="$1"
  local ssh_port="$2"
  shift 2
  local cmd="$1"
  shift || true
  local other_args=("$@")
  local ssh_args=()
  local ssh_suffix_args=()
  if [ "$cmd" ]; then
    ssh_suffix_args+=("$cmd")
  fi
  ssh_args+=("${other_args[@]}")

  # Avoid failures when the forwarded host port is reused across runs.
  # The VM host key changes every boot, so the old key must be removed.
  if [ -f "$vm_path/known_hosts" ]; then
    ssh-keygen -R "[127.0.0.1]:${ssh_port}" -f "$vm_path/known_hosts" >/dev/null 2>&1 || true
  fi
  ssh \
      -i "$vm_path/id_rsa" \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile="$vm_path/known_hosts" \
      -p "$ssh_port" \
      "${ssh_args[@]}" \
      "root@127.0.0.1" \
      "${ssh_suffix_args[@]}"
}

cmd_ssh() {
  local help_msg="Usage: $0 remove [-f] <name>
remove a virtual machine.

       -n     port name
       -h     help.
"
  local OPTARG OPTIND
  local port_name=ssh
  while getopts ":n:h" opt; do
    case "${opt}" in
      n)
        port_name="$OPTARG"
        ;;
      h)
        echo "$help_msg" >&2
        return
        ;;
      \?)
        echo "$help_msg" >&2
        return 1
        ;;
    esac
  done
  shift $((OPTIND -1))

  # 远程连接虚拟机
  # $1 name
  local name="$1"
  test "$name"
  shift

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  parse_hostfwd "$scheme_json"
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 获取到 ssh 端口
  local ssh_port="${vm_status["port-vm-${name}-${port_name}"]}"
  if [ ! "$ssh_port" ]; then
    echo "no such port: $port_name" >&2
    return 1
  fi

  # 执行连接
  cmd_call_ssh "$VM_PATH" "$ssh_port" "$@"
}

cmd_sftp(){
  # $1 name
  local name="$1"
  test "$name"
  shift 1

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  parse_hostfwd "$scheme_json"
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 获取到 ssh 端口
  local ssh_port="${vm_status["port-vm-${name}-ssh"]}"

  # 调用 sftp
  sftp \
      -r \
      -i "$VM_PATH/id_rsa" \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile="$VM_PATH/known_hosts" \
      -P "$ssh_port" \
      "$@" \
      "root@127.0.0.1"
}

cmd_scp(){
  # $1 name
  local name="$1"
  test "$name"
  shift 1

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  parse_hostfwd "$scheme_json"
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 获取到 ssh 端口
  local ssh_port="${vm_status["port-vm-${name}-ssh"]}"

  # 调用 scp
  scp \
      -r \
      -i "$VM_PATH/id_rsa" \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile="$VM_PATH/known_hosts" \
      -P "$ssh_port" \
      "$@"
}

cmd_ssh_cmd() {
  # 远程执行一个命令
  # $1 name
  # $2 cmd
  local name="$1"
  test "$name"
  local cmd="$2"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  parse_hostfwd "$scheme_json"
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 获取到 ssh 端口
  local ssh_port="${vm_status["port-vm-${name}-ssh"]}"

  # 执行命令
  cmd_call_ssh "$VM_PATH" "$ssh_port" "$cmd"
}

cmd_ssh_cmd_t() {
  # 远程执行一个命令
  # $1 name
  # $2 cmd
  local name="$1"
  test "$name"
  local cmd="$2"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  parse_hostfwd "$scheme_json"
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 获取到 ssh 端口
  local ssh_port="${vm_status["port-vm-${name}-ssh"]}"

  # 执行命令
  cmd_call_ssh "$VM_PATH" "$ssh_port" "$cmd" -tt -q
}

# cmd_create() { extracted to src/qvmm/commands/basic.sh


# cmd_path() { extracted to src/qvmm/commands/basic.sh


cmd_rename() {
  # $1 name
  # $2 new name
  local name="$1"
  test "$name"
  local new_name="$2"
  test "$new_name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否存在
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi
  if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
    echo "can not rename running virtual machine, please stop or kill them first: $name" >&2
    return 1
  fi

  # 检查目标虚拟机是否存在
  if [ "${vm_status["path-vm-${new_name}"]}" == "1" ]; then
    echo "can not rename ${name} to ${new_name}, already exists: ${new_name}" >&2
    return 1
  fi

  # 重命名虚拟机文件夹
  mv "$VM_PATH/vm-$name" "$VM_PATH/vm-$new_name"
}

# cmd_exist() { extracted to src/qvmm/commands/basic.sh


cmd_isrunning() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否存在
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
  fi

  # 输出是否运行
  printf '%d\n' "${vm_status["status-vm-${name}"]}"
}

cmd_pid() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  printf '%d\n' "${vm_status["pid-vm-${name}"]}"
}

cmd_kill() {
  local help_msg="Usage: $0 kill [-signal] <name>
terminate a virtual machine process.

       -signal     same as \"kill\" command
"
  kill_args=()
  local i flag
  for ((i = 1; i <= "$#"; i++)); do
    flag="${*:${i}:1}"
    if [ "${flag:0:1}" != "-" ]; then
      break
    fi
    kill_args+=("$flag")
  done
  shift "$((i-1))"

  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  kill "${kill_args[@]}" "${vm_status["pid-vm-${name}"]}"
}

cmd_killall() {
  local help_msg="Usage: $0 killall [-signal]
terminate all virtual machine process.

       -signal     same as \"kill\" command
"
  kill_args=()
  local i flag
  for ((i = 1; i <= "$#"; i++)); do
    flag="${*:${i}:1}"
    if [ "${flag:0:1}" != "-" ]; then
      break
    fi
    kill_args+=("$flag")
  done
  shift "$((i-1))"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 获取所有已运行的 pid
  get_status "$VM_PATH" "$VM_UUID"
  local name
  local pids=()
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      pids+=("${vm_status["pid-vm-${name}"]}")
    fi
  done

  if [ "${#pids[@]}" == "0" ]; then
    return
  fi

  kill "${kill_args[@]}" "${pids[@]}"
}

cmd_remove() {
  local help_msg="Usage: $0 remove [-f] <name>
remove a virtual machine.

       -f force remove (stop if running)
       -y no confirm
       -h help.
"
  local OPTARG OPTIND
  local force noconfirm
  while getopts ":fyh" opt; do
    case "${opt}" in
      f)
        force=1
        ;;
      y)
        noconfirm=1
        ;;
      h)
        echo "$help_msg" >&2
        return
        ;;
      \?)
        echo "$help_msg" >&2
        return 1
        ;;
    esac
  done
  shift $((OPTIND -1))

  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
    if [ "$force" != "1" ]; then
      echo "virtual machine is running: $name" >&2
      return 1
    fi
    kill -9 "${vm_status["pid-vm-${name}"]}"
  fi

  # 确认移除
  if [ "$noconfirm" != "1" ]; then
    local input
    read -r -p "The data of this virtual machine will be removed. Are you sure? [Y/n] " input
    if [[ ! "$input" =~ ^[yY]?$ ]]; then
      return 1
    fi
  fi

  # 移除虚拟机
  rm -rf "$vm_dir"
}

cmd_clear() {
  # 清空数据磁盘
  local help_msg="Usage: $0 remove [-f] <name>
remove a virtual machine.

       -y no confirm
       -h help.
"
  local OPTARG OPTIND
  local force noconfirm
  while getopts ":yh" opt; do
    case "${opt}" in
      y)
        noconfirm=1
        ;;
      h)
        echo "$help_msg" >&2
        return
        ;;
      \?)
        echo "$help_msg" >&2
        return 1
        ;;
    esac
  done
  shift $((OPTIND -1))

  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 调整系统磁盘镜像
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 确认清空
  if [ "$noconfirm" != "1" ]; then
    local input
    read -r -p "The data of this virtual machine will be removed. Are you sure? [Y/n] " input
    if [[ ! "$input" =~ ^[yY]?$ ]]; then
      return 1
    fi
  fi

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
    kill -9 "${vm_status["pid-vm-${name}"]}"
  fi

  # 从方案读取到所有磁盘配置
  local line
    local disk_id_list=()
    while IFS='' read -r line; do
      disk_id_list+=("$line")
    done < <(jq -r '.disks[].id' <<< "$scheme_json")

    local disk_system_list=()
    while IFS='' read -r line; do
      disk_system_list+=("$line")
    done < <(jq -r '.disks[].system' <<< "$scheme_json")

  mkdir -p "$VM_PATH"

  # 删除虚拟机的内核模块磁盘的快照
  if [ "$VM_CUSTOM_BOOT" != "true" ] && [ "$VM_UEFI" != "true" ]; then
    rm -f "${vm_dir}/kernel-modules.ext4.qcow2"
  fi

  # 删除所有磁盘快照
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    rm -f "${vm_dir}/disk-${disk_id_list[$i]}.qcow2"
  done

  # 清理所有的 nbd 设备
  "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all
}

cmd_get_free_port_n(){
  # $1 最小端口
  local min_port="$1"
  min_port="${min_port:-8192}"
  local n="$2"
  n="${n:-1}"

  # 获取到目前所有已被占用的端口
  declare -A occupied_ports
  while read -r port; do
    port="$(printf '%d' "0x${port}")"
    occupied_ports["$port"]="1"
  done < <(cut -c 16-19 /proc/net/tcp | sed -e '1d')

  # 得到没被占用的n个端口
  local free_ports=()
  local i=0
  port="$min_port"
  while [ "$i" -lt "$n" ]; do
    if [ ! "${occupied_ports[$port]}" ]; then
      free_ports+=("$port")
      i=$((i + 1))
    fi
    port=$((port + 1))
  done

  # 输出
  printf '%s\n' "${free_ports[@]}"
}

get_status() {
  # $1 虚拟机的磁盘总路径
  # $2 方案的uuid
  local vm_path="$1"
  local vm_uuid="$2"
  vm_list=()
  if [ ! -d "$vm_path" ]; then
    return
  fi
  # vm_list 为数组，所有虚拟机的名字
  # vm_status 为 map，为所有虚拟机的状态
  #   path-vm-xxx: 路径状态，0 不存在，1 存在
  #   status-vm-xxx: 运行状态，0 未运行，1 正在运行
  #   pid-vm-xxx: 运行状态，0 未运行，其它 进程的pid
  #   port-vm-xxx-xxx: 所有已转发的端口号，0 未运行，其它 所有已转发的端口号
  local line name pid local_port target port_name

  [[ -v hostfwd_endpoint_to_names ]] || declare -gA hostfwd_endpoint_to_names

  qvmm__status__parse_hostfwd_item() {
    # Input: line like "hostfwd=tcp:127.0.0.1:10022-:22," (trailing comma required)
    # Output: "proto hostport guestaddr guestport"
    local item="$1"
    item="${item%,}"
    item="${item#hostfwd=}"

    local proto rest left right
    proto="${item%%:*}"
    rest="${item#*:}"
    if [ "$proto" != "tcp" ] && [ "$proto" != "udp" ]; then
      return 1
    fi
    if [ "$rest" == "$item" ]; then
      return 1
    fi

    left="${rest%%-*}"
    right="${rest#*-}"
    if [ "$right" == "$rest" ]; then
      return 1
    fi

    local hostaddr hostport guestaddr guestport

    # host part: <hostaddr>:<hostport> (hostaddr may be empty)
    if [[ "$left" =~ ^\[.+\]:[0-9]+$ ]]; then
      hostaddr="${left%:*}"
      hostport="${left##*:}"
    else
      hostport="${left##*:}"
      if [ "$hostport" == "$left" ]; then
        return 1
      fi
      hostaddr="${left%:*}"
    fi
    [[ "$hostport" =~ ^[0-9]+$ ]] || return 1

    # guest part: <guestaddr>:<guestport> (guestaddr may be empty)
    if [[ "$right" =~ ^\[.+\]:[0-9]+$ ]]; then
      guestaddr="${right%:*}"
      guestport="${right##*:}"
    else
      guestport="${right##*:}"
      if [ "$guestport" == "$right" ]; then
        return 1
      fi
      guestaddr="${right%:*}"
    fi
    [[ "$guestport" =~ ^[0-9]+$ ]] || return 1

    local QVMM_FSEP=$'\x1f'
    printf '%s%s%s%s%s%s%s\n' "$proto" "$QVMM_FSEP" "$hostport" "$QVMM_FSEP" "$guestaddr" "$QVMM_FSEP" "$guestport"
  }

  # 获取所有已运行的
  while IFS='' read -r line; do
    name="$(sed -E "s/.*${vm_uuid}-vm-([^[:space:]]+) .*/\1/g" <<< "$line")"
    pid="$(cut -d' ' -f1 <<< "$line")"
    while read -r line1; do
      local parsed proto hostport guestaddr guestport endpoint_key names n
      parsed="$(qvmm__status__parse_hostfwd_item "$line1" 2>/dev/null || true)"
      [ "$parsed" ] || continue
      IFS=$'\x1f' read -r proto hostport guestaddr guestport <<< "$parsed"
      if [ -z "$guestaddr" ]; then
        guestaddr='*'
      fi
      endpoint_key="${proto}|${guestaddr}|${guestport}"
      names="${hostfwd_endpoint_to_names["$endpoint_key"]}"
      [ "$names" ] || continue
      for n in $names; do
        vm_status["port-vm-${name}-${n}"]="$hostport"
      done
    done < <(grep -o 'hostfwd=[^,]*,' <<< "$line")
    vm_status["status-vm-${name}"]=1
    vm_status["pid-vm-${name}"]="$pid"
    vm_list+=("$name")
  done < <(pgrep -fa "$vm_uuid")

  # 获取所有路径存在的
  while IFS='' read -r name; do
    vm_status["path-vm-${name}"]=1
    if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
      vm_status["status-vm-${name}"]=0
      vm_list+=("$name")
    fi
  done < <(find "$vm_path/" -type d -name 'vm-*' -printf '%P\n' | cut -c4-)

  # 将已运行的路径不存在的标记为路径不存在
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      vm_status["path-vm-${name}"]=0
    fi
  done
}

cmd_ip_value() {
  local v
  IFS=. read -ra v <<< "$1"
  echo "$(( (${v[0]} << 24) | (${v[1]} << 16) | (${v[2]} << 8) | (${v[3]}) ))"
}

cmd_cidr_bit_to_netmask() {
  local value=$(( 0xffffffff ^ ((1 << (32 - $1)) - 1) ))
  echo "$(( (value >> 24) & 0xff )).$(( (value >> 16) & 0xff )).$(( (value >> 8) & 0xff )).$(( value & 0xff ))"
}

cmd_cidr_to_broadcast() {
  local value=$(( $(cmd_ip_value $1) | ((1 << (32 - $2)) - 1) ))
  echo "$(( (value >> 24) & 0xff )).$(( (value >> 16) & 0xff )).$(( (value >> 8) & 0xff )).$(( value & 0xff ))"
}

cmd_network(){
  local bridge="$1"
  local cidr="$2"
  local gateway="$3"
  local tun="$4"

  # 删除无效网桥
  local inspect
  if inspect="$(docker network inspect "$bridge" 2>/dev/null)"; then
    [ "$(jq -r '.[0].IPAM.Config[0].Subnet' <<< "$inspect")" == "$cidr" ] || \
      docker network rm "$bridge" > /dev/null
  fi

  # 创建网桥
  docker network inspect "$bridge" > /dev/null 2>&1 || \
    docker network create \
      --subnet "$cidr" \
      --gateway "$gateway" \
      -o com.docker.network.bridge.name="$bridge" \
      "$bridge" \
      > /dev/null

  # 创建 tuntap 设备
  ip link show dev "$tun" > /dev/null 2>&1 || \
    cmd_sudo_ip tuntap add dev "$tun" mode tap

  # 设置 tuntap 设备的 master
  ip link show dev "$tun" | grep -q "master $bridge" || \
    cmd_sudo_ip link set dev "$tun" master "$bridge"
}

cmd_dhcpd() {
  local name="$1"
  local bridge="$2"
  local cidr="$3"
  local gateway="$4"
  local range0="$5"
  local range1="$6"
  local dns="$7"

  # 唯一标识
  local id
  id="$(md5sum <<< "$*" | cut -c-32)"
  local key="qvm-dhcpd-id"

  # 处理已启动的情况
  local inspect
  if inspect="$(docker container inspect "$name" 2>/dev/null)"; then
    if [ "$(jq -r ".[].Config.Labels.\"$key\"" <<< "$inspect")" == "$id" ]; then
      return
    else
      docker container rm -f "$name" > /dev/null
    fi
  fi

  # 创建 dhcpd 数据目录
  local subnet="${cidr%/*}"
  local bit="${cidr#*/}"
  local netmask
  netmask="$(cmd_cidr_bit_to_netmask "$bit")"
  local broadcast
  broadcast="$(cmd_cidr_to_broadcast "$subnet" "$bit")"
  local data_dir="/tmp/qvm-dhcpd-$id"
  printf '
subnet %s netmask %s {
  range %s %s;
  option domain-name-servers %s;
  option routers %s;
  option broadcast-address %s;
  default-lease-time 600;
  max-lease-time 7200;
}
' "$subnet" "$netmask" "$range0" "$range1" "$dns" "$gateway" "$broadcast" \
    | install -Dm644 /dev/stdin "$data_dir/dhcpd.conf"

  # 启动 dhcpd 容器
  docker run \
    -d --rm --init \
    --name "$name" \
    --network "$bridge" \
    -v "${data_dir}:/data" \
    -l "${key}=${id}" \
    networkboot/dhcpd:latest \
    > /dev/null
}

cmd_prepare() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_BRIDGE
  VM_BRIDGE="$(jq -r '.network.name' <<< "$scheme_json")"

  # 创建网络设备
  if [ "$VM_BRIDGE" != "null" ]; then
    local bridge="qvm-${VM_BRIDGE}"
    local tuntap_name="qvm-${VM_BRIDGE}-$name"

    local cidr
    cidr="$(jq -r '.network.cidr' <<< "$scheme_json")"
    test "$cidr" != "null"

    local gateway
    gateway="$(jq -r '.network.gateway' <<< "$scheme_json")"
    test "$gateway" != "null"

    local range0
    range0="$(jq -r '.network.range0' <<< "$scheme_json")"
    test "$range0" != "null"

    local range1
    range1="$(jq -r '.network.range1' <<< "$scheme_json")"
    test "$range1" != "null"

    local dns
    dns="$(jq -r '.network.dns' <<< "$scheme_json")"
    test "$dns" != "null"

    cmd_network "$bridge" "$cidr" "$gateway" "$tuntap_name"
    cmd_dhcpd "qvm-dhcpd-${VM_BRIDGE}" "$bridge" "$cidr" "$gateway" "$range0" "$range1" "$dns"
  fi
}

cmd_vnc() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  exec gvncviewer "$vm_dir/.vnc"
}

cmd_ser() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  exec socat -,echo=0,icanon=0 unix-connect:"$vm_dir/.serial"
}

cmd_par() {
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  exec socat -,echo=0,icanon=0 unix-connect:"$vm_dir/.parallel"
}

cmd_mon() {
  # $1 name
  # $@ cmd
  local name="$1"
  shift || true
  local cmd=("$@")
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  if [ "${#cmd[@]}" != 0 ]; then
    echo "${cmd[*]}" | socat - unix-connect:"$vm_dir/.monitor"
  else
    socat -,echo=0,icanon=0 unix-connect:"$vm_dir/.monitor"
  fi
}

cmd_vncp() {
  # $1 name
  local name="$1"
  local addr_port="$2"
  test "$name"
  if [ ! "$addr_port" ]; then
    echo "invalid parameter: " >&2
    return 1
  fi

  # 检查 ncat
  local has_ncat
  if type ncat >/dev/null 2>&1; then
    has_ncat=1
  else
    # 检查 nginx
    local nginx
    if ! nginx="$(which nginx 2>/dev/null)"; then
      if [ -x "/usr/sbin/nginx" ]; then
        nginx="/usr/sbin/nginx"
      else
        which nginx
      fi
    fi
    "$nginx" -v 2>&1 | grep '^nginx version:'
  fi

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 使用 ncat 代理
  if [ "$has_ncat" == "1" ]; then
    ncat -lkv -p "$addr_port" -c "ncat -U '$vm_dir/.vnc'"
    return
  fi

  # 生成 nginx 配置
  local log_level=info
  local extra
  if [ -f "/usr/lib/nginx/modules/ngx_stream_module.so" ]; then
    extra="${extra}load_module /usr/lib/nginx/modules/ngx_stream_module.so;
"
fi
printf '
%s
events {
	worker_connections 768;
}
stream {
	server {
		listen %s;
		proxy_pass %s;
	}
}
' "$extra" "$addr_port" "unix:$vm_dir/.vnc" | install -Dm644 /dev/stdin "$vm_dir/nginx_vnc.conf"
  exec "$nginx" \
    -g "
      pid $vm_dir/nginx_vnc.pid;
      error_log /dev/stdout $log_level;
      daemon off;
    " \
    -c "$vm_dir/nginx_vnc.conf"
}

cmd_ovmf() {
  local help_msg="Usage: $0 ovmf [options] <NAME>
get ovmf firmware.

supported names:
  MICROVM
  OVMF
  OVMF_CODE
  OVMF_VAR

supported types:
  <none>
  csm
  secboot

       -4              use 4m OVMF
       -t <type>       type
"
  local OPTARG OPTIND
  local use_4m ovmf_type
  while getopts ":t:4h" opt; do
    case "${opt}" in
      t)
        ovmf_type="$OPTARG"
        ;;
      4)
        use_4m=1
        ;;
      h)
        echo "$help_msg" >&2
        return
        ;;
      \?)
        echo "$help_msg" >&2
        return 1
        ;;
    esac
  done
  shift $((OPTIND -1))

  local name="$1"
  if [ "$ovmf_type" ]; then
    name="${name}.${ovmf_type}"
  fi
  if [ "$use_4m" == "1" ]; then
    name="${name}.4m"
  fi
  name="${name}.fd"

  local ovmf_search_path=(
    "/usr/share/ovmf/x64"
    "/usr/share/OVMF"
    "/usr/share/ovmf"
  )
  local path valid_firmware
  for path in "${ovmf_search_path[@]}"; do
    if [ -f "$path/$name" ]; then
      echo "$path/$name"
      return
    fi
  done
  echo "error: no such firmware: ${name}" >&2
  echo
  echo "ovmf search path:"
  for path in "${ovmf_search_path[@]}"; do
    echo "  - $path/$name" >&2
  done >&2
  return 1
}

cmd_virtiofsd() {
  local virtiofsd_paths=(
    "/usr/lib/virtiofsd"
    "/usr/libexec/virtiofsd"
    "/usr/bin/virtiofsd"
  )
  local virtiofsd_path
  for virtiofsd_path in "${virtiofsd_paths[@]}"; do
    if [ -x "$virtiofsd_path" ]; then
      exec "$virtiofsd_path" "$@"
    fi
  done

  exec virtiofsd "$@"
}

cmd_run() {
  local help_msg="Usage: $0 run [options] <name> [kernel argument]
run a virtual machine.

       -d <iso file>   boot from CDROM
       -p              print the command line instead of execute qemu
       -f              foreground mode
       -4              use 4m OVMF (UEFI only)
       -s              redirect console to ttyS0
       -m <size>       memory size
       -n              no default network
       -t <tuntap>     add custom tuntap dev
       -h              help.
"
  local OPTARG OPTIND
  local serial_tty foreground_mode print_mode iso_file memory_size no_default_network tuntap
  while getopts ":sf4pd:m:nt:h" opt; do
    case "${opt}" in
      s)
        serial_tty=1
        ;;
      f)
        foreground_mode=1
        ;;
      4)
        ovmf_4m=1
        ;;
      p)
        print_mode=1
        ;;
      d)
        iso_file="$OPTARG"
        ;;
      m)
        memory_size="$OPTARG"
        ;;
      n)
        no_default_network=1
        ;;
      t)
        tuntap="$OPTARG"
        ;;
      h)
        echo "$help_msg" >&2
        return
        ;;
      \?)
        echo "$help_msg" >&2
        return 1
        ;;
    esac
  done
  shift $((OPTIND -1))

  # $1 name
  local name="$1"
  test "$name"

  # $2 kernel_argument
  local kernel_argument="$2"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"
  local VM_NAME
  VM_NAME="$(jq -r '.name' <<< "$scheme_json")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"
  local VM_MEMORY
  VM_MEMORY="$(jq -r '.memory' <<< "$scheme_json")"
  local VM_TPM
  VM_TPM="$(jq -r '.tpm' <<< "$scheme_json")"
  local VM_APPEND
  VM_APPEND="$(jq -r '.append' <<< "$scheme_json")"
  local VM_BRIDGE
  VM_BRIDGE="$(jq -r '.network.name' <<< "$scheme_json")"
  local VM_BOOT
  VM_BOOT="$(jq -r '.boot' <<< "$scheme_json")"
  local VM_VIRTIOFS
  VM_VIRTIOFS="$(jq -r '.virtiofs' <<< "$scheme_json")"

  if [ ! "$memory_size" ]; then
    memory_size="$VM_MEMORY"
  fi

  # 创建网络设备
  if [ "$VM_BRIDGE" != "null" ]; then
    local bridge="qvm-${VM_BRIDGE}"
    local tuntap_name="qvm-${VM_BRIDGE}-$name"

    local cidr
    cidr="$(jq -r '.network.cidr' <<< "$scheme_json")"
    test "$cidr" != "null"

    local gateway
    gateway="$(jq -r '.network.gateway' <<< "$scheme_json")"
    test "$gateway" != "null"

    local range0
    range0="$(jq -r '.network.range0' <<< "$scheme_json")"
    test "$range0" != "null"

    local range1
    range1="$(jq -r '.network.range1' <<< "$scheme_json")"
    test "$range1" != "null"

    local dns
    dns="$(jq -r '.network.dns' <<< "$scheme_json")"
    test "$dns" != "null"

    cmd_network "$bridge" "$cidr" "$gateway" "$tuntap_name"
    cmd_dhcpd "qvm-dhcpd-${VM_BRIDGE}" "$bridge" "$cidr" "$gateway" "$range0" "$range1" "$dns"
  fi

  # 读取 volume
  local VM_VOLUME
  VM_VOLUME="$(jq -r '.volume' <<< "$scheme_json")"
  declare -A VM_VOLUME_MAP
  if [ "$VM_VOLUME" == "null" ]; then
    VM_VOLUME="{}"
  fi
  eval "$(jq -r '. | to_entries | map("VM_VOLUME_MAP[\"\(.key)\"]=\"\(.value)\"") | .[]' <<< "$VM_VOLUME")"
  local VM_VOLUME_SOURCE VM_VOLUME_TARGET
  VM_VOLUME_SOURCE=()
  VM_VOLUME_TARGET=()
  local source
  for source in "${!VM_VOLUME_MAP[@]}"; do
    VM_VOLUME_SOURCE+=("$source")
    VM_VOLUME_TARGET+=("${VM_VOLUME_MAP["$source"]}")
  done

  # 读取 hostfwd
  parse_hostfwd "$scheme_json"

  # 检查是否已运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
    echo "virtual machine is already running: $name" >&2
    return 1
  fi

  # 虚拟机文件夹
  local vm_dir="$VM_PATH/vm-$name"
  if [ ! -d "$vm_dir" ]; then
    echo "no such virtual machine: $name" >&2
    return 1
  fi

  # 从方案读取到所有磁盘配置
  local line
    local disk_id_list=()
    while IFS='' read -r line; do
      disk_id_list+=("$line")
    done < <(jq -r '.disks[].id' <<< "$scheme_json")

    local disk_size_list=()
    while IFS='' read -r line; do
      disk_size_list+=("$line")
    done < <(jq -r '.disks[].size' <<< "$scheme_json")

    local disk_system_list=()
    while IFS='' read -r line; do
      disk_system_list+=("$line")
    done < <(jq -r '.disks[].system' <<< "$scheme_json")

  # 清理所有的 nbd 设备
  "$SHELLDIR/libexec/qvmm/safe_nbd_device_mounter.sh" disconnect_all

  if [ "$VM_BOOT" == "kernel" ]; then
    # 确保内核模块的磁盘的快照存在
    if [ ! -f "$vm_dir/kernel-modules.ext4.qcow2" ]; then
      echo "build snapshot: $vm_dir/kernel-modules.ext4.qcow2"
      qemu-img create -f qcow2 -b "$VM_PATH/kernel-modules.ext4.qcow2" -F qcow2 "$vm_dir/kernel-modules.ext4.qcow2"
    fi
  fi

  # 确保配置文件存在
  if [ ! -f "$vm_dir/config.env" ]; then
    touch "$vm_dir/config.env"
  fi
  local CUSTOM_TAP_MAC
  source "$vm_dir/config.env"

  # 确保 nvram 正确
  if [ "$VM_BOOT" == "uefi" ]; then
    local ovmf_args=()
    if [ "$ovmf_4m" == "1" ]; then
      ovmf_args+=("-4")
    fi
    local ovmf_var
    ovmf_var="$(cmd_ovmf "${ovmf_args[@]}" "OVMF_VARS")"
    nvram_size="$(stat -c '%s' "$ovmf_var")"

    if [ -f "$vm_dir/nvram.fd" ]; then
      cur_nvram_size="$(stat -c '%s' "$vm_dir/nvram.fd")"
      if [ "$cur_nvram_size" == "$nvram_size" ]; then
        if ! "$SHELLDIR/efivar.py" -f "$vm_dir/nvram.fd" check -q; then
          echo "error: invalid nvram.fd: $vm_dir/nvram.fd" >&2
          echo "remove or fix it and try again" >&2
          return 1
        fi
      else
        if ! "$SHELLDIR/efivar.py" -f "$vm_dir/nvram.fd" dump -t "$ovmf_var" > "$vm_dir/nvram.fd.tmp" 2>/dev/null; then
          echo "error: invalid nvram.fd: $vm_dir/nvram.fd" >&2
          echo "remove or fix it and try again" >&2
          return 1
        fi
        mv "$vm_dir/nvram.fd.tmp" "$vm_dir/nvram.fd"
      fi
    else
      install -Dm644 "$ovmf_var" "$vm_dir/nvram.fd"
    fi
  fi

  if [ "$tuntap" ]; then
    # mac 地址随机生成
    if [ ! "$CUSTOM_TAP_MAC" ]; then
      CUSTOM_TAP_MAC="$(printf '52:54:00:%02x:%02x:%02x' "$((RANDOM%256))" "$((RANDOM%256))" "$((RANDOM%256))")"
    fi
    printf '\nCUSTOM_TAP_MAC=%s\n' "$CUSTOM_TAP_MAC" > "$vm_dir/config.env"
  fi

  ensure_vm_instance_disks_exist "$vm_dir" "$VM_PATH" "$scheme_json" disk_id_list disk_size_list disk_system_list

  # 内核参数
  local kernel_args=()

  # 域名设置
  kernel_args+=("systemd.hostname=${name}")

  # 串口设置
  if [ "$serial_tty" == "1" ]; then
    kernel_args+=("console=ttyS0")
  fi

  # scheme 自定义 append（用于追加内核 cmdline 参数）
  # 注意：VM_APPEND 可能为 "null"（未设置）
  if [ -n "$VM_APPEND" ] && [ "$VM_APPEND" != "null" ]; then
    kernel_args+=("$VM_APPEND")
  fi

  # 自定义内核参数
  if [ "$kernel_argument" ]; then
    kernel_args+=("$kernel_argument")
  fi

  # qemu 参数
  local qemu_args=()

  # 名称参数
  qemu_args+=("-name" "${VM_NAME}-${VM_UUID}-vm-${name}")

  # 机器选择
  qemu_args+=("-machine" "q35")

  # kvm 支持
  qemu_args+=("-accel" "kvm")

  # 内存设置
  qemu_args+=("-m" "$memory_size")

  # 添加avx支持
  qemu_args+=("-cpu" "host")

  # CPU 设置
  # 默认使用宿主机逻辑 CPU 数（nproc）
  # 说明：这里对齐的是 vCPU 总数，不强求与宿主机完全一致的 NUMA/拓扑。
  local host_cpus
  host_cpus="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
  if ! [[ "$host_cpus" =~ ^[0-9]+$ ]] || [ "$host_cpus" -lt 1 ]; then
    host_cpus=4
  fi
  qemu_args+=("-smp" "${host_cpus},sockets=1,cores=${host_cpus},threads=1")

  # bios 设置
  if [ "$VM_BOOT" == "uefi" ]; then
    local ovmf_args=()
    if [ "$ovmf_4m" == "1" ]; then
      ovmf_args+=("-4")
    fi
    local ovmf_code
    ovmf_code="$(cmd_ovmf "${ovmf_args[@]}" "OVMF_CODE")"
    qemu_args+=(
      "-drive" "file=$ovmf_code,format=raw,readonly=on,if=pflash"
      "-drive" "file=$vm_dir/nvram.fd,format=raw,if=pflash"
    )
  fi

  # 引导信息
  local device_order_describe=""

  # 磁盘配置参数
  local index=0
  if [ "$VM_BOOT" == "kernel" ]; then
    qemu_args+=(
      "-drive" "file=$vm_dir/kernel-modules.ext4.qcow2,format=qcow2,index=0,media=disk"
    )
    device_order_describe+="$(printf '0:disk')
"
    kernel_args+=(
      "lib_modules=/dev/sda"
    )
    index=1
  fi
  local i
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    qemu_args+=(
      "-drive" "file=$vm_dir/disk-${disk_id_list[$i]}.qcow2,format=qcow2,index=${index},media=disk,if=virtio"
    )
    device_order_describe+="$(printf '%d:disk:%s' "$index" "virtio")
"
    index=$((index+1))
  done

  # USB 支持
  qemu_args+=(
    "-device" "qemu-xhci"
  )

  # VNC 支持
  if [ "$foreground_mode" == "1" ]; then
    qemu_args+=(
      "-display" "gtk"
    )
  else
    qemu_args+=(
      "-display" "vnc=unix:$vm_dir/.vnc"
    )
  fi

  # monitor 连接支持
  qemu_args+=(
    "-monitor" "unix:$vm_dir/.monitor,server,nowait"
  )

  # 串口连接支持
  qemu_args+=(
    "-serial" "unix:$vm_dir/.serial,server,nowait"
  )

  # 并口连接支持
  qemu_args+=(
    "-parallel" "unix:$vm_dir/.parallel,server,nowait"
  )

  # TPM 设备支持
  if [ "$VM_TPM" == "true" ]; then
    mkdir -p "$vm_dir/.swtpm"
    swtpm --version >/dev/null
    swtpm socket --tpmstate "dir=$vm_dir/.swtpm" --ctrl "type=unixio,path=$vm_dir/.swtpm/swtpm-sock" --log level=20 --tpm2 &> "$vm_dir/.swtpm.log" &
    swtpm_pid="$!"
    qemu_args+=(
      "-chardev" "socket,id=chr_tpm,path=$vm_dir/.swtpm/swtpm-sock"
      "-tpmdev" "emulator,id=tpm0,chardev=chr_tpm"
      "-device" "tpm-tis,tpmdev=tpm0"
    )
  fi

  # 主机目录的挂载
  if [ "$VM_VIRTIOFS" == "true" ]; then
    local virtiofsd_pids=()

    # memdev/numa 属于整机级别配置（不随 volume 数量变化）。
    local memdev_size="$memory_size"
    if [[ "$memdev_size" =~ ^[0-9]+$ ]]; then
      memdev_size="${memdev_size}M"
    fi
    qemu_args+=(
      "-object" "memory-backend-file,id=mem0,size=${memdev_size},mem-path=/dev/shm,share=on"
      "-numa" "node,memdev=mem0"
    )

    local id
    for ((i = 0; i < ${#VM_VOLUME_SOURCE[@]}; i++)); do
      id="id_$(printf '%s' "${VM_VOLUME_SOURCE[$i]}" | md5sum | cut -c-24)"
      if [ "${VM_VOLUME_SOURCE[$i]:0:1}" == "/" ]; then
        cmd_virtiofsd "--socket-path=$vm_dir/.virtiofs-$id" "--shared-dir=${VM_VOLUME_SOURCE[$i]}" &> "$vm_dir/.virtiofs-${id}.log" &
        virtiofsd_pids+=("$!")
      else
        mkdir -p "$vm_dir/volume-${VM_VOLUME_SOURCE[$i]}"
        cmd_virtiofsd "--socket-path=$vm_dir/.virtiofs-$id" "--shared-dir=$vm_dir/volume-${VM_VOLUME_SOURCE[$i]}" &> "$vm_dir/.virtiofs-${id}.log" &
        virtiofsd_pids+=("$!")
      fi
      qemu_args+=(
        "-chardev" "socket,id=${id},path=$vm_dir/.virtiofs-$id"
        "-device" "vhost-user-fs-pci,queue-size=1024,chardev=${id},tag=${id}"
      )
    done
  else
    local id
    for ((i = 0; i < ${#VM_VOLUME_SOURCE[@]}; i++)); do
      id="id_$(printf '%s' "${VM_VOLUME_SOURCE[$i]}" | md5sum | cut -c-24)"
      if [ "${VM_VOLUME_SOURCE[$i]:0:1}" == "/" ]; then
        qemu_args+=(
          "-virtfs" "local,path=${VM_VOLUME_SOURCE[$i]},mount_tag=${id},security_model=none,id=${id}"
        )
      else
        mkdir -p "$vm_dir/volume-${VM_VOLUME_SOURCE[$i]}"
        qemu_args+=(
          "-virtfs" "local,path=$vm_dir/volume-${VM_VOLUME_SOURCE[$i]},mount_tag=${id},security_model=mapped-xattr,id=${id}"
        )
      fi
    done
  fi

  # 网络参数
  if [ "$no_default_network" != "1" ]; then
    # 端口转发
    local hostfwd_args=""
    local free_ports
    local legacy_count=0
    for ((i = 0; i < ${#VM_HOSTFWD_NAME[@]}; i++)); do
      if [ "${VM_HOSTFWD_KIND[$i]}" == "legacy" ]; then
        legacy_count=$((legacy_count + 1))
      fi
    done

    if [ "$legacy_count" -gt 0 ]; then
      # shellcheck disable=SC2207
      free_ports=($(cmd_get_free_port_n 12282 "$legacy_count"))
    else
      free_ports=()
    fi

    local legacy_i=0
    for ((i = 0; i < ${#VM_HOSTFWD_NAME[@]}; i++)); do
      if [ "${VM_HOSTFWD_KIND[$i]}" == "raw" ]; then
        local v="${VM_HOSTFWD_TARGET[$i]}"
        if [[ "$v" == *","* ]]; then
          echo "invalid hostfwd rule (contains comma): ${VM_HOSTFWD_NAME[$i]}=$v" >&2
          return 1
        fi
        v="${v#hostfwd=}"
        hostfwd_args+=",hostfwd=${v}"
      else
        hostfwd_args+=",hostfwd=tcp:127.0.0.1:${free_ports[$legacy_i]}-${VM_HOSTFWD_TARGET[$i]}"
        legacy_i=$((legacy_i + 1))
      fi
    done

    qemu_args+=(
      "-netdev" "user${hostfwd_args},id=eth"
      "-device" "virtio-net-pci,netdev=eth"
    )
    device_order_describe+="$(printf '%s:netdev' "eth")
"
  fi
  if [ "$tuntap" ]; then
    qemu_args+=(
      "-netdev" "tap,id=eth_c,ifname=${tuntap},script=$SHELLDIR/libexec/qvmm/qemu-ifup,downscript=no"
      "-device" "virtio-net-pci,netdev=eth_c,mac=$CUSTOM_TAP_MAC"
    )
    device_order_describe+="$(printf '%s:netdev:%s' "eth_c" "tap")
"
  fi
  if [ "$VM_BRIDGE" != "null" ]; then
    qemu_args+=(
      "-netdev" "tap,id=eth_tuntap,ifname=${tuntap_name},script=$SHELLDIR/libexec/qvmm/qemu-ifup,downscript=no"
      "-device" "virtio-net-pci,netdev=eth_tuntap"
    )
    device_order_describe+="$(printf '%s:netdev:%s' "eth_tuntap" "tap")
"
  fi

  # 若引导设备有变化，则重置引导顺序
  if [ "$VM_BOOT" == "uefi" ]; then
    local old_device_order_md5
    old_device_order_md5="$(cat "$vm_dir/device-order.md5" 2>/dev/null || true)"
    local new_device_order_md5
    new_device_order_md5="$(printf '%s' "$device_order_describe" | md5sum | cut -c-32)"
    if [ "$old_device_order_md5" != "$new_device_order_md5" ]; then
      # 重置引导顺序
      cmd_efivar delete "$name" 8be4df61-93ca-11d2-aa0d-00e098032b8c BootOrder || true
      printf '%s' "$device_order_describe" > "$vm_dir/device-order.txt"
      printf '%s' "$new_device_order_md5" > "$vm_dir/device-order.md5"
    fi
  fi

  # 引导参数
  if [ "$iso_file" ]; then
    qemu_args+=(
      "-boot" "d"
      "-cdrom" "$iso_file"
    )
  elif [ "$VM_BOOT" == "kernel" ]; then
    # 内核配置参数
    qemu_args+=(
      "-kernel" "$VM_PATH/vmlinuz"
      "-initrd" "$VM_PATH/initramfs.img"
    )

    # 内核参数
    qemu_args+=(
      "-append" "${kernel_args[*]}"
    )
  fi

  qemu_args+=(
    "-chardev" "stdio,id=s1,signal=off"
    "-device" "isa-serial,chardev=s1"
  )

  # 启动虚拟机
  if [ "$print_mode" == "1" ]; then
    printf 'qemu-system-x86_64'
    local arg
    for arg in "${qemu_args[@]}"; do
      if [ "${arg:0:1}" == "-" ]; then
        printf ' \\\n '
      fi
      printf ' %s' "$arg"
    done
    printf '\n'
  else
    if [ "$foreground_mode" == "1" ]; then
      exec qemu-system-x86_64 "${qemu_args[@]}"
    else
      # 0.5 秒之后，虚拟机仍在运行则表示成功
      sleep 0.5 &
      local wait_pid="$!"

      # 后台启动 qemu 进程，如果挂了则打印日志并停止等待
      (
        exit_code=0
        if [ "$serial_tty" == "1" ]; then
          qemu-system-x86_64 "${qemu_args[@]}"
        else
          qemu-system-x86_64 "${qemu_args[@]}" >"$vm_dir/qemu.log" 2>&1 || exit_code="$?"
          cat "$vm_dir/qemu.log" >&2
        fi
        cat <<< "$exit_code" > "$vm_dir/qemu.exit"
        kill "$wait_pid"
      ) &
      local qemu_bash_pid="$!"

      # 等待 0.5 秒或 qemu 退出
      if ! wait "$wait_pid"; then
        local exit_code
        exit_code="$(cat "$vm_dir/qemu.exit")"

        if [ "$VM_TPM" == "true" ]; then
          # 杀死 swtpm 进程
          kill "$swtpm_pid" &>/dev/null || true
          wait "$swtpm_pid" || true
        fi

        if [ "$VM_VIRTIOFS" == "true" ]; then
          # 杀死所有的 virtiofsd 进程并打印日志
          local virtiofsd_exit_code
          for ((i = 0; i < ${#VM_VOLUME_SOURCE[@]}; i++)); do
            kill "${virtiofsd_pids[$i]}" &>/dev/null || true
            virtiofsd_exit_code=0
            wait "${virtiofsd_pids[$i]}" || virtiofsd_exit_code="$?"
            id="id_$(printf '%s' "${VM_VOLUME_SOURCE[$i]}" | md5sum | cut -c-24)"
            if [ "${VM_VOLUME_SOURCE[$i]:0:1}" == "/" ]; then
              printf 'exec: %s\nexit code: %d\nlog: ' \
                "virtiofsd --socket-path=$vm_dir/.virtiofs-$id --shared-dir=${VM_VOLUME_SOURCE[$i]}" \
                "$virtiofsd_exit_code"
            else
              printf 'exec: %s\nexit code: %d\nlog: ' \
                "virtiofsd --socket-path=$vm_dir/.virtiofs-$id --shared-dir=$vm_dir/volume-${VM_VOLUME_SOURCE[$i]}" \
                "$virtiofsd_exit_code"
            fi
            cat "$vm_dir/.virtiofs-${id}.log"
            printf '\n'
          done
        fi

        return "$exit_code"
      fi
      kill "$qemu_bash_pid"

      # 连接串口
      if [ "$serial_tty" == "1" ]; then
        socat -,echo=0,icanon=0 unix-connect:"$vm_dir/.serial"
      fi

      # 重置终端输入输出
      reset -I 2>/dev/null || true
    fi
  fi
}

cmd_usb_list() {
  # 获取 qemu 的参数
  # $1 name
  local name="$1"
  test "$name"

  cmd_mon "$name" 'info block' | sed -nE '/^drive-usb-disk-/{s/^drive-usb-disk-([[:digit:]]*)/\1/g;p}'
}

cmd_usb_add() {
  # 获取 qemu 的参数
  # $1 name
  # $2 type  虚拟磁盘类型 qcow2|raw
  # $3 path  虚拟磁盘路径
  local name="$1"
  local type="$2"
  local path="$3"
  test "$name"
  test "$type"
  test "$path"

  declare -A usbs
  local i
  while read -r i; do
    usbs["$i"]=1
  done < <(cmd_mon "$name" 'info block' | sed -nE '/^drive-usb-disk-/{s/^drive-usb-disk-([[:digit:]]*) .*/\1/g;p}')
  i=1
  while [ "${usbs["$i"]}" == 1 ]; do
    i=$((i+1))
  done

  cmd_mon "$name" "drive_add 0 file=$path,format=$type,id=drive-usb-disk-$i,if=none
device_add usb-storage,drive=drive-usb-disk-$i,id=usb-disk-$i"
}

cmd_usb_del() {
  # 获取 qemu 的参数
  # $1 name
  # $2 i
  local name="$1"
  local i="$2"
  test "$name"
  test "$i"

  cmd_mon "$name" "device_del usb-disk-$i
drive_del drive-usb-disk-$i"
}

cmd_usb_help() {
  printf 'Usage: %s usb COMMAND
Virtial machine usb device manager

Commands:
  list [name]                  list all usb device
  add [name] [type] [path]     add a usb device
  del [name] [index]           del a usb device

  help
' "$0"
}

cmd_usb() {
  local cmd="$1"
  shift 2>/dev/null || true
  [ "$cmd" == "" ] && cmd=help  # default command
  [ "$cmd" == "-h" ] || [ "$cmd" == "--help" ] && cmd=help
  if ! type "cmd_usb_$cmd" >/dev/null 2>&1; then
    cmd_usb_help
    return 1
  fi
  cmd_usb_$cmd "$@"
}

cmd_efivar_help() {
  printf 'Usage: %s efivar COMMAND <name>
Virtial machine efi variables manager

Commands:
  list                  list all EFI variables
  cat                   cat a variable
  delete                delete a variable
  put                   put a variable from stdin
  tidy                  tidy variables

  help
' "$0"
}

cmd_efivar() {
  local cmd="$1"
  shift 2>/dev/null || true
  [ "$cmd" == "" ] && cmd=help  # default command
  [ "$cmd" == "-h" ] || [ "$cmd" == "--help" ] && cmd=help
  if ! type "cmd_efivar_$cmd" >/dev/null 2>&1; then
    declare -A cmd_map
    cmd_map["list"]=1
    cmd_map["cat"]=1
    cmd_map["delete"]=1
    cmd_map["put"]=1
    cmd_map["tidy"]=1
    if [ "${cmd_map[$cmd]}" != "1" ]; then
      cmd_efivar_help
      return 1
    fi

    # $1 name
    local name="$1"
    test "$name"
    shift 1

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
      return 1
    fi
    local ovmf_var
    ovmf_var="$(cmd_ovmf "${ovmf_args[@]}" "OVMF_VARS")"
    if [ ! -f "$vm_dir/nvram.fd" ]; then
      install -Dm644 "$ovmf_var" "$vm_dir/nvram.fd"
    fi
    "$SHELLDIR/efivar.py" -f "$vm_dir/nvram.fd" "$cmd" "$@"
    return
  fi
  cmd_efivar_$cmd "$@"
}

cmd_cmdline() {
  # 获取 qemu 的参数
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 获取到 pid
  local pid="${vm_status["pid-vm-${name}"]}"

  # 获取到 cmdline
  tr '\0' ' ' < "/proc/${pid}/cmdline" | sed -e 's/ -/ \\\n  -/g' -e '$s/ $/\n/g'
}

cmd_stop() {
  # 远程连接虚拟机
  # $1 name
  local name="$1"
  test "$name"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 发送关机信号
  cmd_mon "$name" 'system_powerdown'
}

cmd_stopall() {
  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 获取所有机器状态
  get_status "$VM_PATH" "$VM_UUID"

  # 对所有机器发送关机信号
  local ssh_port
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      cmd_mon "$name" 'system_powerdown'
    fi
  done
}

cmd_chvt() {
  # 远程连接虚拟机
  # $1 name
  local name="$1"
  test "$name"
  local n="$2"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 获取方案变量
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"

  # 检查是否已经运行
  get_status "$VM_PATH" "$VM_UUID"
  if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
    if [ "${vm_status["path-vm-${name}"]}" != "1" ]; then
      echo "no such virtual machine: $name" >&2
      return 1
    fi
    echo "virtual machine is not running: $name" >&2
    return 1
  fi

  # 发送关机信号
  cmd_mon "$name" sendkey "ctrl-alt-f${n}" 1
}

cmd_check() {
  type ssh > /dev/null
  docker --version
  docker ps > /dev/null
  docker run --rm busybox:musl true
  touch /dev/kvm
  jq --version
  qemu-img --version
  qemu-system-x86_64 --version
  cmd_virtiofsd --version
  gzip --version
  python3 --version
  printf 'OVMF: '
  cmd_ovmf OVMF_CODE
  echo "ok"
}

cmd_check_dev() {
  type ssh > /dev/null
  systemd-run --version
  docker --version
  docker ps > /dev/null
  docker run --rm busybox:musl true
  touch /dev/kvm
  jq --version
  qemu-img --version
  qemu-nbd --version
  qemu-system-x86_64 --version
  type mkfs.ext4 > /dev/null
  type mkfs.vfat > /dev/null
  mkfs.vfat --help 2>/dev/null
  cpio --version
  fakeroot --version
  gzip --version
  type socat > /dev/null
  type gvncviewer > /dev/null
  type ip > /dev/null
  grub-install --version
  losetup --version
  type kpartx > /dev/null
  kpartx | head -1 || true
  local ovmf_path=(
    "/usr/share/ovmf/x64/OVMF.fd"
    "/usr/share/ovmf/OVMF.fd"
  )
  local ovmf valid_ovmf
  for ovmf in "${ovmf_path[@]}"; do
    if [ -f "$ovmf" ]; then
      valid_ovmf="$ovmf"
      break
    fi
  done
  if [ ! "$valid_ovmf" ]; then
    echo "no such firmware: $ovmf" >&2
    return 1
  fi
  echo "ok"
}


# cmd_help() is extracted to src/qvmm/commands/help.sh
# main() is replaced by src/qvmm/main.sh + src/qvmm/dispatch.sh
