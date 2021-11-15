#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"


if [ "$UID" == "0" ]; then
  if [ "$1" != "mkfs" ]; then
    echo "not allowed" >&2
    exit 1
  fi
fi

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
modprobe virtio_pci
modprobe virtio_blk
modprobe sd_mod
modprobe ext4
modprobe crc32c_generic
#modprobe atkbd
#modprobe libps2
#modprobe i8042

echo "prepare switch_root ..."
mkdir -p /new_root
mount -t ext4 /dev/vda1 /new_root
while [ ! -x /new_root/sbin/init ]; do
  echo "Error: no /new_root/sbin/init" >&2
  ash
done

mkdir -p /new_root/sys /new_root/proc /new_root/dev
mount -o bind /sys /new_root/sys
mount -o bind /proc /new_root/proc
mount -o bind /dev /new_root/dev

echo "switch_root ..."
exec switch_root /new_root /sbin/init
'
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
  kernel_image_tag="qemu-kernel/$id:latest"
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

  # 创建模块的磁盘镜像
  local modules_size
  modules_size="$(du -s "$tmp_modules" | cut -d $'\t' -f 1)"
  rm -f "$dist/kernel-modules.ext4.img"
  qemu-img create -f raw "$dist/kernel-modules.ext4.img" "$(printf '%.0f' "$((modules_size*8/7))")K"
  mkfs.ext4 -F -O ^has_journal "$dist/kernel-modules.ext4.img" >/dev/null

  # 复制模块到磁盘镜像
  local tmp_modules_mnt
  tmp_modules_mnt="$(mktemp -d /tmp/qemu_vm_tmp_mnt_XXXXXXX)"
  sudo bash -c "
    mount -t ext4 '$dist/kernel-modules.ext4.img' '$tmp_modules_mnt'
    cp -r '$tmp_modules/modules/'* '$tmp_modules_mnt'
    umount '$tmp_modules_mnt'
    exit
  "
  rm -rf "$tmp_modules_mnt"

  # 生成 rootfs 根目录
  modules=(
    virtio_pci
      virtio_ring
      virtio
    virtio_blk
    sd_mod
      t10-pi
    ext4
      mbcache
      jbd2
      crc16
    crc32c_generic
  )
  tmp_rootfs="$(mktemp -d /tmp/qemu_vm_tmp_rootfs_XXXXXXX)"
  "$SHELLDIR/busybox_rootfs.sh" install_rootfs "$tmp_rootfs"
  "$SHELLDIR/busybox_rootfs.sh" install_busybox "$tmp_rootfs/usr/bin"
  "$SHELLDIR/initramfs.sh" install_modules "$tmp_modules/modules" "$tmp_rootfs" "${modules[@]}"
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
  cmd_check_scheme
  
  # TODO 检查是否在运行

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
  local VM_INSTALLER
  eval "VM_INSTALLER=\"$(jq -r '.installer' <<< "$scheme_json")\""

  mkdir -p "$VM_PATH"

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

  # 创建所有虚拟磁盘
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi

    # 删除所有虚拟机的快照
    find "$VM_PATH" -maxdepth 1 -type d -name 'vm-*' -exec rm -f "{}/disk-${disk_id_list[$i]}.qcow2" \;

    # 创建磁盘
    local disk_path="$VM_PATH/disk-${disk_id_list[$i]}.qcow2"
    echo "build: $disk_path"
    rm -f "$disk_path"
    qemu-img create -f qcow2 "$disk_path" "${disk_size_list[$i]}"
  done

  # 绑定磁盘到系统 nbd 设备
  local nbd_device_list=()   # 每个元素类似 /dev/nbd0 的格式
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    if [ "${disk_system_list[$i]}" != "true" ]; then
      continue
    fi
    nbd_device_list+=("$("$SHELLDIR/safe_nbd_device_mounter.sh" connect "$VM_PATH/disk-${disk_id_list[$i]}.qcow2")")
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
  fstab_str='/dev/sda /lib/modules ext4 ro,relatime 0 2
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

  # 安装 rootfs
  # shellcheck disable=SC2086
  sudo $VM_INSTALLER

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
}

cmd_list() {
  cmd_check_scheme

  # 加载方案
  local scheme_json
  scheme_json="$(cat "$SCHEME")"

  local VM_PATH
  eval "VM_PATH=\"$(jq -r '.path' <<< "$scheme_json")\""
  find "$VM_PATH" -type d -name 'vm-*' -printf '%P\n' | cut -c4-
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

cmd_remove() {
  cmd_check_scheme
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

cmd_run() {
  local help_msg="Usage: $0 run [-g] <name>
run a virtual machine.

       -g with graphic
       -h help.
"
  local OPTARG OPTIND
  local with_graphic
  while getopts ":gh" opt; do
    case "${opt}" in
      g)
        with_graphic=1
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

  # TODO 检查是否已运行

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

  # 获取和储存转发用的空闲端口
  local ssh_port
  ssh_port="$(cmd_get_free_port 12282)"
  if [ ! "$ssh_port" ]; then
    return 1
  fi

  # 图形界面参数
  local qemu_args=()
  if [ "$with_graphic" != "1" ]; then
    qemu_args+=("-nographic")
  fi

  # 名称参数
  qemu_args+=("-name" "${VM_UUID}-vm-${name}")

  # 内核配置参数
  qemu_args+=(
    "-kernel" "$VM_PATH/vmlinuz"
    "-initrd" "$VM_PATH/initramfs.img"
  )

  # 磁盘配置参数
  qemu_args+=(
    "-drive" "file=$VM_PATH/kernel-modules.ext4.img,format=raw,index=0,media=disk,cache=unsafe"
  )
  for ((i = 0; i < ${#disk_id_list[@]}; i++)); do
    qemu_args+=(
      "-drive" "file=$vm_dir/disk-${disk_id_list[$i]}.qcow2,format=qcow2,index=$((i+1)),media=disk,if=virtio"
    )
  done

  # 网络参数
  qemu_args+=(
    "-net" "user,hostfwd=tcp::$ssh_port-:22"
    "-net" "nic"
  )

  # 启动虚拟机
  qemu-system-x86_64 \
    -machine pc-q35-5.1,accel=kvm \
    -m 2048 \
    -smp 4,sockets=4,cores=1,threads=1 \
    "${qemu_args[@]}"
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
  remove <name>         remove a virtial machines

  run <name>            run the virtial machine (background)
  run -g <name>         run the virtial machine (gui)
  kill <name>           kill a virtial machine
  killall               kill all virtial machines

  ssh <name>            ssh to a virtial machine shell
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

