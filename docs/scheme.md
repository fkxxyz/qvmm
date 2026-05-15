## 简介

本文是方案配置文档，文档为 json 格式，接下来逐一介绍每个字段

## name

方案名称，string 类型，必选。不可含有引号、空格等特殊字符，长度不超过 64



## uuid

方案的 uuid，string 类型，必选。全球唯一，请用 uuidgen 生成



## memory

默认运行内存大小，number 类型，必选。单位为 m，例如 1024 代表 1G 运行内存



## tpm

是否启用 tpm 设备，bool 类型，可选。默认为 false。

如果该值为 true，则需要宿主机安装 [swtpm](https://github.com/stefanberger/swtpm)



## path

虚拟机磁盘等数据存放的位置，string 类型，必选。支持环境变量

支持的环境变量包括：

- SCHEMEDIR scheme 文件所在目录的绝对路径（自动注入；等价别名 SCHEME_DIR）



## boot

引导方式，string 类型，必选。有以下引导方式可选

- kernel

  直接引导内核和 initramfs

- legacy

  传统的 bios+mbr 磁盘引导

- uefi

  uefi 引导



## bootloader

引导器，string 类型，可选，仅在 boot 值为 legacy 或 uefi 才生效，有以下引导器可选

- grub

  [grub](https://www.gnu.org/software/grub/) 引导器

引导逻辑分别为

- legacy 寻找第一块磁盘的第一个分区作为活动分区
- uefi 寻找第一块磁盘的第一个 vfat 文件系统的分区，作为其 ESP 分区



## kernel

内核，string 类型，可选。

- 当 boot 值为 kernel 时，会生成内核到主机文件系统中由 qemu 直接加载
- 当 boot 值为 legacy 或 uefi 时，会生成内核到虚拟机文件系统中由引导器加载
- 如果该值为空，则表示不生成内核，那么必须在 docker 或 installer 字段里确保自行生成了内核，否则系统无法启动。
- 该值为 rootfs，则表示使用 Dockerfile 里的 /boot/vmlinuz 和 /boot/initramfs.img

### 自定义内核 Dockerfile（路径模式）

从 v0.x 起（以实际代码为准），kernel 字段除了内置内核 id 之外，还支持直接指定 **Dockerfile 路径** 来构建内核（qvmm 会用 docker build 构建镜像，并从镜像中复制出内核与模块）。

支持的路径形式：

- 以 `/` 开头：绝对路径 Dockerfile（允许包含环境变量，如 `$HOME/...`，会进行一次 shell 风格展开）
- 以 `./` 开头：相对路径 Dockerfile（相对 **scheme 文件所在目录**；同样允许环境变量展开）

当使用路径模式时，Docker build 的默认 context 为 Dockerfile 所在目录。

内核镜像必须提供以下产物路径：

- `/boot/vmlinuz`
- `/lib/modules`

有以下内核可选

- debian
- ubuntu-20
- archlinux
- alpine



## append

内核参数，string 类型，可选



## docker

用 docker 安装支持，object 类型，可选。有如下字段

### file

[Dockerfile](https://docs.docker.com/engine/reference/builder/) 的路径，string 类型，可选。如果不指定该 file 字段，那么后面的 context 字段必须指定且含有 Dockerfile

该字段支持环境变量展开；可使用 `$SCHEMEDIR` 来引用 scheme 文件所在目录，例如：

`"$SCHEMEDIR/rootfs.Dockerfile"`

### tag

docker image [tag](https://docs.docker.com/engine/reference/commandline/build/#tag-an-image--t)，string 类型，必选。会在 build 阶段根据 Dockerfile 制作出的 docker 镜像的 tag

### context

docker build [context](https://docs.docker.com/engine/reference/commandline/build/#description)，string 类型，可选。docker build 的构建上下文

该字段支持环境变量展开；例如将 scheme 目录作为 context：

`"$SCHEMEDIR"`

### use_tag

避免制作 tag，boolean 类型，可选。如果指定了该字段，则优先使用现有的 tag 而非构建。



## installer

安装命令，string 类型，可选。支持环境变量，可写任意命令，支持的环境变量

- QVMM_PATH qvmm工具所在目录
- ROOTFS 已挂载好的根路径
- VM_PATH 上述 path 字段对应的路径
- SCHEMEDIR scheme 文件所在目录的绝对路径（自动注入；等价别名 SCHEME_DIR）



## fstab

是否自动构建 fstab，boolean 类型，可选，默认为 true。

注意，当 installer 字段没有生成 fstab 且没有自动生成 fstab 时，除根分区之外的其它分区将不会自动挂载



## ssh

是否自动生成 ssh key，boolean 类型，可选，默认为 true。

注意，当 installer 字段没有生成 ssh key 且没有自动生成 ssh key 时，ssh 命令和依赖 ssh 的命令将无法使用



## config

分区全部已写入完毕，需要做的调整命令，string 类型，可选。支持环境变量，可写任意命令，支持的环境变量

- QVMM_PATH qvmm工具所在目录
- ROOTFS 已挂载好的根路径
- VM_PATH 上述 path 字段对应的路径
- SCHEMEDIR scheme 文件所在目录的绝对路径（自动注入；等价别名 SCHEME_DIR）



## virtiofs

与主机的共享文件夹时是否使用 virtiofs 来代替 9pfs，boolean类型，可选，默认为 false。



## volume

与主机的共享文件夹列表，object 类型，可选。object 中每一个 key-value 对都对应一个共享文件夹，其意义如下

### key

主机路径（host path），string 类型，必选。即可以是路径，也可以是一个 id，当它为 id 时，路径会被持久化到 虚拟磁盘的同路径中

### value

虚拟机内路径（guest path），string 类型，必选



## hostfwd

要转发到主机的端口规则，object 类型，可选。object 中每一个 key-value 对应一个要转发的端口，其意义如下。默认会包含 {"ssh":":22"}（除非显式提供 ssh）。

### key

名称，string 类型，必选。是 qvmm list 中会显示的名称，以此找到转发到的主机端口号。只能是大小写字母或数字或下划线 '_'

### value

string 类型，必选。支持两种写法：

1) **旧写法（legacy）**：虚拟机内地址 `ip:port`（ip 可省略，表示 guest 侧任意地址），例如：

- `":22"`
- `"127.0.0.1:80"`
- `"[::1]:22"`

该写法下，qvmm 会自动选择主机空闲端口（从 12282 起扫描），并绑定到 `127.0.0.1`。

2) **QEMU hostfwd 直通写法（raw）**：直接写 QEMU user-net 的 `hostfwd` 规则（可选带 `hostfwd=` 前缀），例如：

- `"tcp:127.0.0.1:10022-:22"`
- `"hostfwd=tcp::8080-127.0.0.1:80"`（省略 hostaddr）
- `"udp:[::1]:5353-:5353"`

该写法下，qvmm 会将规则原样传给 QEMU；端口冲突等错误由 QEMU 直接报错。

注意：value **不允许包含逗号 `,`**，否则会被视为非法。



## disks

磁盘列表，array 类型，必选。数组中每个元素都是 object 类型，格式如下

### id

id，string 类型，必选。qcow2虚拟磁盘会以 id 命名，不能与其它磁盘的 id 重复

### size

磁盘总大小，string 类型，可选。格式与 [qemu-img](https://linux.die.net/man/1/qemu-img) 的 size 参数相同，例如 16G。如果该值为空，则表示 build 时不要构建该磁盘（该磁盘文件必须提前存在）

### system

是否为系统盘，boolean 类型，可选，默认为 false。

- true 该磁盘会在每次 build 时重建，并删除掉所有该磁盘的快照，不要在里面保存重要数据
- false 表示该磁盘为数据盘，会在每次 run 时建立，重新 build 不会影响数据盘，只要执行 clear 才会清空数据盘

### partitions

分区列表，array 类型，可选。数组中每个元素都是 object 类型，格式如下

#### fs_type

文件系统类型，string 类型，可选。目前支持的文件系统类型有 ext4、vfat

#### fs_label

分区的标签，string 类型，可选

#### size

分区尺寸，string 类型，必选。格式与 fdisk 的 [SIZE](https://man7.org/linux/man-pages/man8/fdisk.8.html#SIZES) 格式相同（没有+/-符号），例如 16G。如果该值为 full，则表示该分区充满整个磁盘

#### mount_point

虚拟机内挂载点，string 类型，可选。
