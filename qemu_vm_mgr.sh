#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"

declare -A vm_status

if [ "$UID" == "0" ]; then
  if [ "$1" != "mkfs" ]; then
    echo "not allowed execution as root" >&2
    exit 1
  fi
fi


qvm_tools_tag="qvm-tools:latest"

cmd_kernel() {
  # 列出所有支持的内核
  # shellcheck disable=SC2012
  ls -1 "$SHELLDIR/kernel" | sed -nE '/.+\.Dockerfile/{s/(.+)\.Dockerfile/\1/g;p}'
}

cmd_print_initramfs_init() {
  # shellcheck disable=SC2016
  printf '%s' '#!/usr/bin/busybox ash
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

echo "mounting /dev /sys /proc ..."
mount -t devtmpfs devtmpfs /dev -o nosuid,mode=0755
mount -t sysfs sysfs /sys -o nosuid,noexec,nodev
mount -t proc proc /proc -o nosuid,noexec,nodev

[ -c /dev/null ] || mknod -m 666 /dev/null c 1 3
[ -c /dev/kmsg ] || mknod -m 660 /dev/kmsg c 1 11
[ -c /dev/ptmx ] || mknod -m 666 /dev/ptmx c 5 2

[ -d /dev/pts ] || mkdir -m 755 /dev/pts
mount -t devpts -o gid=5,mode=0620,noexec,nosuid devpts /dev/pts

[ -d /dev/shm ] || mkdir /dev/shm
mount -t tmpfs -o nodev,nosuid,noexec shm /dev/shm

set -- $(cat /proc/cmdline)

echo "loading modules ..."

# block & filesystem
modprobe virtio_pci
modprobe virtio_blk
modprobe ahci
modprobe sd_mod
modprobe ext4
modprobe crc32c_generic
modprobe 9pnet_virtio
modprobe 9p

# keyboard
#modprobe atkbd
#modprobe libps2
#modprobe i8042

echo "prepare switch_root ..."
mkdir -p /new_root
mount -t ext4 /dev/vda1 /new_root

echo "prepare /lib/modules ..."
mkdir -p /new_root/lib/modules
while [ ! -b /dev/sda ]; do
  echo "Error: no /dev/sda" >&2
  ash
done
mount -t ext4 /dev/sda /new_root/lib/modules

echo "prepare hostname ..."
if grep -Eq "(^|.*[[:space:]])systemd\\.hostname=" "/proc/cmdline"; then
  mkdir -p /new_root/etc
  sed -nE "s/(^|.*[[:space:]])systemd\\.hostname=([^[:space:]]*).*/\\2/;p" "/proc/cmdline" > "/new_root/etc/hostname"
  hostname -F "/new_root/etc/hostname"
fi

echo "prepare init ..."
while [ ! -x /new_root/sbin/init ] && [ ! -h /new_root/sbin/init ]; do
  echo "Error: no init" >&2
  ash
done

mkdir -p /new_root/sys /new_root/proc /new_root/dev
mount -o bind /sys /new_root/sys
mount -o bind /proc /new_root/proc
mount -o bind /dev /new_root/dev
mount -o bind /dev/pts /new_root/dev/pts

echo "switch_root ..."
exec switch_root /new_root /sbin/init
'
}

cmd_build_initramfs() {
  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_KERNEL_ID
  VM_KERNEL_ID="$(jq -r '.kernel' <<< "$scheme_json")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""

  NO_BUILD_KERNEL_MODULES_DISK=1 cmd_kernel_make "$VM_PATH" "$VM_KERNEL_ID"
}

cmd_build_kernel() {
  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_KERNEL_ID
  VM_KERNEL_ID="$(jq -r '.kernel' <<< "$scheme_json")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""

  cmd_kernel_make "$VM_PATH" "$VM_KERNEL_ID"
}

cmd_kernel_make() {
  # 创建 linux kernel 和 initramfs 到指定目录
  # $1 dist directory
  # $2 kernel id
  dist="$1"
  id="$2"
  [ "$dist" ] || return 1
  [ "$id" ] || return 1
  if [ ! -f "${SHELLDIR}/kernel/${id}.Dockerfile" ]; then
    echo "Unsupported kernel: $id" >&2
    return 1
  fi

  # 创建镜像
  local kernel_image_tag="qemu-kernel/$id:latest"
  docker image build -t "$kernel_image_tag" - < "${SHELLDIR}/kernel/${id}.Dockerfile"

  # 从镜像中复制出内核和模块
  local container
  container="qemu_vm_tmp_container_$(date '+%F-%H-%M-%S-%N')"
  docker container create --name "$container" "$kernel_image_tag" ''
  mkdir -p "$dist"
  docker container cp "${container}:/boot/vmlinuz" "$dist/vmlinuz"
  local tmp_modules
  tmp_modules="$(mktemp -d /tmp/qemu_vm_tmp_modules_XXXXXXX)"
  docker container cp "${container}:/lib/modules" "$tmp_modules"
  docker container rm "$container"

  if [ "$NO_BUILD_KERNEL_MODULES_DISK" != "1" ]; then
    # 创建临时的模块的磁盘镜像
    local tmp_module_disk="$(mktemp /tmp/qemu_vm_kernel-modules.ext4_XXXXXXXX.qcow2)"

    # 创建模块的磁盘镜像
    local modules_size
    modules_size="$(du -s "$tmp_modules" | cut -d $'\t' -f 1)"
    qemu-img create -f qcow2 "$tmp_module_disk" "$((modules_size*5))K"
    "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect_all
    local nbd_device
    nbd_device="$("$SHELLDIR/safe_nbd_device_mounter.sh" connect "$tmp_module_disk")"
    sudo mkfs.ext4 -F -O ^has_journal "$nbd_device" >/dev/null

    # 复制模块到磁盘镜像
    local tmp_modules_mnt
    tmp_modules_mnt="$(mktemp -d /tmp/qemu_vm_tmp_mnt_XXXXXXX)"
    sudo bash -c "
      mount -t ext4 '$nbd_device' '$tmp_modules_mnt'
      cp -r '$tmp_modules/modules/'* '$tmp_modules_mnt'
      umount '$tmp_modules_mnt'
      exit
    "
    rm -rf "$tmp_modules_mnt"
    "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect "$nbd_device"

    # 磁盘镜像生效
    mv "$tmp_module_disk" "$dist/kernel-modules.ext4.qcow2"
  fi

  # 生成 initramfs.img
  modules=(
    virtio_pci
      virtio_ring
      virtio
    virtio_blk
    sd_mod
      scsi_mod
      t10-pi
        crc-t10dif
          crct10dif_common
    ahci
      libahci
      libata
        scsi_mod
    ext4
      mbcache
      jbd2
      crc16
    9pnet_virtio
    9p
      9pnet
    crc32c_generic
  )
  tmp_rootfs="$(mktemp -d /tmp/qemu_vm_tmp_rootfs_XXXXXXX)"
  "$SHELLDIR/busybox_rootfs.sh" install_rootfs "$tmp_rootfs"
  "$SHELLDIR/busybox_rootfs.sh" install_busybox "$tmp_rootfs/usr/bin"
  "$SHELLDIR/busybox_rootfs.sh" install_zstd "$tmp_rootfs"
  "$SHELLDIR/initramfs.sh" install_modules "$tmp_modules/modules" "$tmp_rootfs" "${modules[@]}"
  find "$tmp_rootfs/lib/modules" -type f -name '*.zst' -exec zstd -d --rm {} \;
  install -Dm755 /dev/stdin "$tmp_rootfs/init" < <(cmd_print_initramfs_init)
  "$SHELLDIR/initramfs.sh" make "$tmp_rootfs" "$dist/initramfs.img"
  rm -rf "$tmp_rootfs"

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
}

cmd_mkfs() {
  # 格式化分区
  # $1 device
  # $2 分区格式
  local device="$1"
  local fs_type="$2"
  case "$fs_type" in
    "ext4")
      mkfs.ext4 -F -O ^has_journal "$device" >/dev/null
      ;;
    *)
      echo "Unsupported fs_type: $fs_type" >&2
  esac
}

cmd_build(){
  # 构建磁盘镜像
  # $1 script
  local SCRIPT="$1"

  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  # 从方案读取公共配置
  local VM_NAME
  VM_NAME="$(jq -r '.name' <<< "$scheme_json")"
  local work_dir="/tmp/qemu_vm.$VM_NAME"
  local ROOTFS="$work_dir/rootfs"
  local VM_KERNEL_ID
  VM_KERNEL_ID="$(jq -r '.kernel' <<< "$scheme_json")"
  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  local VM_UUID
  VM_UUID="$(jq -r '.uuid' <<< "$scheme_json")"
  local VM_INSTALLER
  eval "VM_INSTALLER=\"$(jq -r '.installer' <<< "$scheme_json")\""

  # 读取 volume
  declare -A VM_VOLUME_MAP
  eval "$(jq -r '.volume | to_entries | map("VM_VOLUME_MAP[\"\(.key)\"]=\"\(.value)\"") | .[]' <<< "$scheme_json")"
  local VM_VOLUME_SOURCE VM_VOLUME_TARGET
  IFS=$'\n' VM_VOLUME_SOURCE=($(sort <<< "${!VM_VOLUME_MAP[@]}")); unset IFS
  VM_VOLUME_TARGET=()
  local source
  for source in "${VM_VOLUME_SOURCE[@]}"; do
    VM_VOLUME_TARGET+=("${VM_VOLUME_MAP["$source"]}")
  done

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

  cmd_build_tools

  mkdir -p "$VM_PATH"

  # 删除所有虚拟机的内核模块磁盘的快照
  find "$VM_PATH" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/kernel-modules.ext4.qcow2" \;

  # 建立 kernel 和 initramfs
  cmd_kernel_make "$VM_PATH" "$VM_KERNEL_ID"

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
  "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect_all

  # 创建所有系统临时虚拟磁盘
  local tmp_disk_dir
  tmp_disk_dir="$(mktemp -d /tmp/qemu_vm_disks_XXXXXXXX)"
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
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
    local tmp_disk_path="$tmp_disk_dir/disk-${disk_id_list[$i]}.qcow2"
    nbd_device_list+=("$("$SHELLDIR/safe_nbd_device_mounter.sh" connect "$tmp_disk_path")")
  done

  # 对所有磁盘进行分区，并挂载
  local partition_fs_type_list partition_size_list partition_mount_point_list
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi

    # 从方案读取到所有的分区配置
      local partition_fs_type_list=()
      while IFS='' read -r line; do
        partition_fs_type_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].fs_type" <<< "$scheme_json")

      if [ "${#partition_fs_type_list[@]}" -gt 4 ]; then
        echo "mbr分区表无法大于4个主分区" >&2
        return 1
      fi

      local partition_size_list=()
      while IFS='' read -r line; do
        partition_size_list+=("$line")
      done < <(jq -r ".disks[$i].partitions[].size" <<< "$scheme_json")

      local partition_mount_point_list=()
      while IFS='' read -r line; do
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
    printf "$fdisk_cmd" | sudo fdisk "${nbd_device_list[$i]}" >/dev/null

    # 格式化分区
    for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
      sudo "$0" mkfs "${nbd_device_list[$i]}p$((j+1))" "${partition_fs_type_list[$j]}"
    done

    # 挂载分区
    for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
      sudo mkdir -p "${ROOTFS}${partition_mount_point_list[$j]}"
      sudo mount "${nbd_device_list[$i]}p$((j+1))" "${ROOTFS}${partition_mount_point_list[$j]}"
    done
  done

  # 生成 fstab 配置
  local fstab_str
  fstab_str='/dev/sda /lib/modules ext4 rw,relatime 0 2
'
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
  for ((i = 0; i < ${#VM_VOLUME_SOURCE[@]}; i++)); do
    # 对 volume 挂载
    fstab_str="${fstab_str}host${i} ${VM_VOLUME_TARGET[i]} 9p trans=virtio,msize=10485760,access=0 0 0
"
  done

  # 安装 rootfs
  # shellcheck disable=SC2086
  sudo $VM_INSTALLER

  # 检查 init 程序
  if [ ! -x "${ROOTFS}/sbin/init" ] && [ ! -h "${ROOTFS}/sbin/init" ]; then
    echo "no init file in rootfs. please check installer script." >&2
    "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect_all
    return 1
  fi

  # 写入 fstab
  sudo install -Dm644 /dev/stdin "${ROOTFS}/etc/fstab" <<< "$fstab_str"

  # 写入 ssh authorized_keys
  if [ ! -f "$VM_PATH/id_rsa" ]; then
    ssh-keygen -t rsa -f "$VM_PATH/id_rsa" -N ''
  fi
  sudo install -Dm644 "$VM_PATH/id_rsa.pub" "${ROOTFS}/root/.ssh/authorized_keys"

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
      sudo rm -rf "${ROOTFS}${partition_mount_point_list[$j]}"
      sudo mkdir -p "${ROOTFS}${partition_mount_point_list[$j]}"
    done
  done

  # 解绑虚拟磁盘
  for ((i = ${#nbd_device_list[@]} - 1; i >= 0; i--)); do
    "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect "${nbd_device_list[$i]}"
  done

  # 生效所有创建的虚拟磁盘
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi

    # 删除所有虚拟机的快照
    find "$VM_PATH" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/disk-${disk_id_list[$i]}.qcow2" \;

    # 生效磁盘
    local tmp_disk_path="$tmp_disk_dir/disk-${disk_id_list[$i]}.qcow2"
    local disk_path="$VM_PATH/disk-${disk_id_list[$i]}.qcow2"
    mv "$tmp_disk_path" "$disk_path"
  done
  rm -rf "$tmp_disk_dir"
}

cmd_build_tools() {
  # 构建工具镜像
  docker build -t "$qvm_tools_tag" "$SHELLDIR/tools"
}

cmd_sudo_ip() {
  docker run -it --rm --net=host --cap-add=NET_ADMIN -v /dev/net/tun:/dev/net/tun "$qvm_tools_tag" ip "$@"
}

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
  get_status "$VM_PATH" "$VM_UUID"

  # 确保有机器
  if [ "${#vm_list[@]}" == "0" ]; then
    echo "no virtual machines" >&2
    return
  fi

  # 列表
  printf '%-12s%8s%8s%8s\n' "VM Name" "Status" "Pid" "Port"
  local name status
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      status="running"
    else
      status="stopped"
    fi
    printf '%-12s%8s%8s%8s\n' \
      "${name}" \
      "${status}" \
      "${vm_status["pid-vm-${name}"]}" \
      "${vm_status["port-vm-${name}"]}"
  done
}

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
  if [ "$cmd" ]; then
    ssh_args+=("-o" "RemoteCommand=$cmd")
  fi
  ssh_args+=("${other_args[@]}")
  ssh \
      -i "$vm_path/id_rsa" \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile="$vm_path/known_hosts" \
      -p "$ssh_port" \
      "${ssh_args[@]}" \
      "root@127.0.0.1"
}

cmd_ssh() {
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
  local ssh_port="${vm_status["port-vm-${name}"]}"

  # 执行连接
  cmd_call_ssh "$VM_PATH" "$ssh_port" "$@"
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
  local ssh_port="${vm_status["port-vm-${name}"]}"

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
  local ssh_port="${vm_status["port-vm-${name}"]}"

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
  local ssh_port="${vm_status["port-vm-${name}"]}"

  # 执行命令
  cmd_call_ssh "$VM_PATH" "$ssh_port" "$cmd" -tt -q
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

  # 重命名虚拟机文件夹
  mv "$VM_PATH/vm-$name" "$VM_PATH/vm-$new_name"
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

cmd_get_free_port(){
  # $1 最小端口
  local port="$1"
  port="${port:-8192}"
  local ports
  ports="$(cut -c 16-19 /proc/net/tcp)"
  while echo "$ports" | grep -q "$(printf '%.4X' "$port")"; do
    port=$((port+1))
  done
  echo $port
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
  #   port-vm-xxx: ssh端口号，0 未运行，其它 ssh的端口号
  local line name pid port

  # 获取所有已运行的
  while IFS='' read -r line; do
    name="$(sed -E "s/.*${vm_uuid}-vm-([^[:space:]]+) .*/\1/g" <<< "$line")"
    pid="$(cut -d' ' -f1 <<< "$line")"
    port="$(sed -E 's/.*,hostfwd=tcp::([[:digit:]]+)-:22[^[:digit:]].*/\1/g' <<< "$line")"
    vm_status["status-vm-${name}"]=1
    vm_status["pid-vm-${name}"]="$pid"
    vm_status["port-vm-${name}"]="$port"
    vm_list+=("$name")
  done < <(pgrep -fa "$vm_uuid")

  # 获取所有路径存在的
  while IFS='' read -r name; do
    vm_status["path-vm-${name}"]=1
    if [ "${vm_status["status-vm-${name}"]}" != "1" ]; then
      vm_status["status-vm-${name}"]=0
      vm_list+=("$name")
    fi
  done < <(find "$vm_path" -type d -name 'vm-*' -printf '%P\n' | cut -c4-)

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

  exec socat -,echo=0,icanon=0 unix-connect:"$vm_dir/.monitor"
}

cmd_run() {
  local help_msg="Usage: $0 run [options] <name> [kernel argument]
run a virtual machine.

       -d <iso file>   boot from CDROM
       -s              redirect console to ttyS0
       -m <size>       memory size
       -h              help.
"
  local OPTARG OPTIND
  local serial_tty iso_file memory_size
  while getopts ":sd:m:h" opt; do
    case "${opt}" in
      s)
        serial_tty=1
        ;;
      d)
        iso_file="$OPTARG"
        ;;
      m)
        memory_size="$OPTARG"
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
  local VM_APPEND
  VM_APPEND="$(jq -r '.append' <<< "$scheme_json")"
  local VM_BRIDGE
  VM_BRIDGE="$(jq -r '.network.name' <<< "$scheme_json")"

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
  declare -A VM_VOLUME_MAP
  eval "$(jq -r '.volume | to_entries | map("VM_VOLUME_MAP[\"\(.key)\"]=\"\(.value)\"") | .[]' <<< "$scheme_json")"
  local VM_VOLUME_SOURCE VM_VOLUME_TARGET
  IFS=$'\n' VM_VOLUME_SOURCE=($(sort <<< "${!VM_VOLUME_MAP[@]}")); unset IFS
  VM_VOLUME_TARGET=()
  local source
  for source in "${VM_VOLUME_SOURCE[@]}"; do
    VM_VOLUME_TARGET+=("${VM_VOLUME_MAP["$source"]}")
  done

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
  "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect_all

  # 确保内核模块的磁盘的快照存在
  if [ ! -f "$vm_dir/kernel-modules.ext4.qcow2" ]; then
    echo "build snapshot: $vm_dir/kernel-modules.ext4.qcow2"
    qemu-img create -f qcow2 -b "$VM_PATH/kernel-modules.ext4.qcow2" -F qcow2 "$vm_dir/kernel-modules.ext4.qcow2"
  fi

  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    local disk_path="$vm_dir/disk-${disk_id_list[$i]}.qcow2"
    if [ -f "$disk_path" ]; then
      continue
    fi
    if [ "${disk_system_list[$i]}" == "true" ]; then
      # 是系统磁盘，创建快照
      echo "build snapshot: $disk_path"
      qemu-img create -f qcow2 -b "$VM_PATH/disk-${disk_id_list[$i]}.qcow2" -F qcow2 "$disk_path"
    else
      # 是数据磁盘，创建磁盘
      echo "build: $disk_path"
      qemu-img create -f qcow2 "$disk_path" "${disk_size_list[$i]}"

      # 从方案读取到所有的分区配置
        local partition_fs_type_list=()
        while IFS='' read -r line; do
          partition_fs_type_list+=("$line")
        done < <(jq -r ".disks[$i].partitions[].fs_type" <<< "$scheme_json")

        if [ "${#partition_fs_type_list[@]}" -gt 4 ]; then
          echo "mbr分区表无法大于4个主分区" >&2
          return 1
        fi

        local partition_size_list=()
        while IFS='' read -r line; do
          partition_size_list+=("$line")
        done < <(jq -r ".disks[$i].partitions[].size" <<< "$scheme_json")

        local partition_mount_point_list=()
        while IFS='' read -r line; do
          partition_mount_point_list+=("$line")
        done < <(jq -r ".disks[$i].partitions[].mount_point" <<< "$scheme_json")

      # 清理所有的 nbd 设备
      "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect_all

      # 绑定磁盘到系统 nbd 设备
      local nbd_device
      nbd_device="$("$SHELLDIR/safe_nbd_device_mounter.sh" connect "$disk_path")"

      # 分区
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
      printf "$fdisk_cmd" | sudo fdisk "$nbd_device" >/dev/null

      # 格式化分区
      for ((j = 0; j < ${#partition_fs_type_list[@]}; j++)); do
        sudo "$0" mkfs "${nbd_device}p$((j+1))" "${partition_fs_type_list[$j]}"
      done

      # 解绑磁盘
      "$SHELLDIR/safe_nbd_device_mounter.sh" disconnect "${nbd_device}"
    fi
  done

  # 内核参数
  local kernel_args=()

  # 域名设置
  kernel_args+=("systemd.hostname=${name}")

  # 串口设置
  if [ "$serial_tty" == "1" ]; then
    kernel_args+=("console=ttyS0")
  fi

  # 自定义内核参数
  if [ "$kernel_argument" ]; then
    kernel_args+=("$kernel_argument")
  fi

  # 获取和储存转发用的空闲端口
  local ssh_port
  ssh_port="$(cmd_get_free_port 12282)"
  if [ ! "$ssh_port" ]; then
    return 1
  fi

  # qemu 参数
  local qemu_args=()

  # 名称参数
  qemu_args+=("-name" "${VM_NAME}-${VM_UUID}-vm-${name}")

  # kvm 支持
  qemu_args+=("-machine" "pc-q35-5.1,accel=kvm")

  # 内存设置
  qemu_args+=("-m" "$memory_size")

  # CPU 设置
  qemu_args+=("-smp" "4,sockets=4,cores=1,threads=1")

  # 引导参数
  if [ "$iso_file" ]; then
    qemu_args+=(
      "-boot" "d"
      "-cdrom" "$iso_file"
    )
  else
    # 内核配置参数
    qemu_args+=(
      "-kernel" "$VM_PATH/vmlinuz"
      "-initrd" "$VM_PATH/initramfs.img"
    )
  fi

  # 磁盘配置参数
  qemu_args+=(
    "-drive" "file=$vm_dir/kernel-modules.ext4.qcow2,format=qcow2,index=0,media=disk"
  )
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    qemu_args+=(
      "-drive" "file=$vm_dir/disk-${disk_id_list[$i]}.qcow2,format=qcow2,index=$((i+1)),media=disk,if=virtio"
    )
  done

  # USB 支持
  qemu_args+=(
    "-device" "piix3-usb-uhci"
  )

  # VNC 支持
  qemu_args+=(
    "-vnc" "unix:$vm_dir/.vnc"
  )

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

  # 主机目录的挂载
  for ((i = 0; i < ${#VM_VOLUME_SOURCE[@]}; i++)); do
    if [ "${VM_VOLUME_SOURCE[i]:0:1}" == "/" ]; then
      qemu_args+=(
        "-virtfs" "local,path=${VM_VOLUME_SOURCE[i]},mount_tag=host${i},security_model=none,id=host${i}"
      )
    else
      mkdir -p "$vm_dir/volume-${VM_VOLUME_SOURCE[i]}"
      qemu_args+=(
        "-virtfs" "local,path=$vm_dir/volume-${VM_VOLUME_SOURCE[i]},mount_tag=host${i},security_model=mapped-xattr,id=host${i}"
      )
    fi
  done

  # 网络参数
  qemu_args+=(
    "-netdev" "user,hostfwd=tcp::$ssh_port-:22,id=eth"
    "-device" "virtio-net-pci,netdev=eth"
  )
  if [ "$VM_BRIDGE" != "null" ]; then
    qemu_args+=(
      "-netdev" "tap,id=eth_tuntap,ifname=${tuntap_name},script=$SHELLDIR/qemu-ifup,downscript=no"
      "-device" "virtio-net-pci,netdev=eth_tuntap"
    )
  fi

  # 引导参数
  if [ "$iso_file" ]; then
    qemu_args+=(
      "-boot" "d"
      "-cdrom" "$iso_file"
    )
  else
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
  qemu-system-x86_64 "${qemu_args[@]}" &
  local qemu_pid="$!"

  # 等待 0.5 秒，如果虚拟机进程不存在则报错
  sleep 0.5
  if [ ! -d "/proc/$qemu_pid" ]; then
    return 1
  fi

  # 连接串口
  if [ "$serial_tty" == "1" ]; then
    trap "" SIGINT
    exec socat -,echo=0,icanon=0 unix-connect:"$vm_dir/.serial"
  fi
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

  # 获取到 ssh 端口
  local ssh_port="${vm_status["port-vm-${name}"]}"

  # 执行连接
  cmd_call_ssh "$VM_PATH" "$ssh_port" 'poweroff &'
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

  # 对所有机器执行 poweroff
  local ssh_port
  for name in "${vm_list[@]}"; do
    if [ "${vm_status["status-vm-${name}"]}" == "1" ]; then
      ssh_port="${vm_status["port-vm-${name}"]}"
      cmd_call_ssh "$VM_PATH" "$ssh_port" 'poweroff &'
    fi
  done
}


cmd_help(){
  printf 'Usage: %s COMMAND
Virtial machines manager.
Require the SCHEME variable, which is the path of the scheme file

Commands:
  scheme                print the scheme format help
  kernel                list supported kernels

  build                 build system virtual disk image

  list                  list all virtial machines
  create <name>         create a new virtial machine
  rename <name> <new name>         rename a virtial machine
  exist <name>          the virtial machine exists
  remove <name>         remove a virtial machines

  run <name>            run the virtial machine
  pid <name>            get a virtial machine pid
  kill <name>           kill a virtial machine
  killall               kill all virtial machines

  vnc <name>            connect to virtial machine graphic gui by vnc
  mon <name>            connect to virtial machine monitor console
  ser <name>            connect to virtial machine serial console
  par <name>            connect to virtial machine parallel console

  ssh <name>            ssh to a virtial machine shell
  ssh_cmd <name>        ssh to execute a command
  ssh_cmd_t <name>      ssh to execute a command with tty
  stop <name>           ssh to power a virtial machine
  stopall               ssh to power off all a virtial machine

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

