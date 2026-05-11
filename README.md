# qvmm

## 简介

想用 qemu 来测试自己的 rootfs 或想搭建虚拟机开发和测试环境，但止步于繁琐的虚拟机创建过程和复杂的 qemu 参数？就算用 [virt-manager](https://virt-manager.org/) 也要自己下载 iso 镜像和界面安装花费大量时间？

该项目是一个 qemu 的包装，解决了这些痛点，您只需要编写一个 Dockerfile，qvmm 便能够转换为 qcow2 格式的虚拟磁盘，并能够用 qemu 启动它！只要你熟悉编写 Dockerfile ，那么该项目将比 [vagrant](https://www.vagrantup.com/) 更容易使用，全部精力只需维护一个 Dockerfile 和一些基本配置，无需自己下载 iso 镜像，无需关心虚拟磁盘的创建，告别繁琐的 qemu 参数配置



为什么选择 qvmm？

- 容易使用：用 Dockerfile 代替安装盘，从此告别下载 iso 来安装虚拟机
- 强大功能：支持 qemu 很多功能（快照、共享文件夹），还能快速基于一个 Dockerfile 配置运行多个实例，如同 docker 的 image 与 container 的关系一样，提高生产力
- 可扩展性：不止能够随意写 Dockerfile 来定制 rootfs，还能够随意选择引导方式、引导器、内核参数、甚至自定义内核



## 快速开始

先检查运行环境（确保所需的依赖已经装上）

```shell
./qvmm check_dev
```

如果提示 command not found ，则需要手动根据自己的发行版，安装所缺少的包。



首先，编写第一个 Dockerfile，保存到自己的家目录 ~/qvmm/debian/Dockerfile

```dockerfile
FROM debian:buster-slim

# 配置镜像站
RUN printf 'deb [trusted=yes] http://mirrors.ustc.edu.cn/debian buster main contrib non-free\n' > /etc/apt/sources.list && \
    printf 'APT::Install-Recommends "false";\nAPT::Install-Suggests "false";\n' > /etc/apt/apt.conf.d/no-recommends-suggests && \
    apt-get update && apt-get install -y ca-certificates && apt-get clean && rm -rf /var/lib/apt/lists/* && \
    sed -i 's/http:/https:/g' /etc/apt/sources.list

RUN apt-get update

# 安装基础系统
RUN apt-get install -y busybox kmod systemd systemd-sysv network-manager openssh-client openssh-server

# 基础配置
RUN \
    # 设置时区
    ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime && \
    # 设置 root 目录
    rm -rf /root && cp -r /etc/skel /root && chmod 700 /root && \
    # 设置 root 密码
    printf 'root:root' | chpasswd && \
    # ssh server 允许 root 用户登录
    sed -i 's/#PermitRootLogin .*/PermitRootLogin yes/g' /etc/ssh/sshd_config && \
    # 设置自启
    systemctl enable ssh && \
    true
```

可看到，该 Dockerfile 与普通 Dockerfile 不同的是安装了 systemd，只需要确保 /sbin/init 有效虚拟机即可正常启动



然后编写第一个方案文件，保存到 ~/qvmm/debian/scheme.json

```json
{
  "name": "debian",
  "uuid": "796af5d0-ea81-4257-a8fb-2be8749583ad",
  "memory": 1024,
  "path": "$HOME/.cache/qvmm/debian",
  "boot": "kernel",
  "kernel": "debian",
  "docker": {
    "file": "$HOME/qvmm/debian/Dockerfile",
    "tag": "qvmm-debian:latest"
  },
  "volume": {
    "$HOME": "/mnt"
  },
  "disks": [
    {
      "id": "system",
      "size": "2G",
      "system": true,
      "partitions": [
        {
          "fs_type": "ext4",
          "fs_label": "sys",
          "size": "full",
          "mount_point": "/"
        }
      ]
    },
    {
      "id": "data",
      "size": "16G",
      "partitions": [
        {
          "fs_type": "ext4",
          "fs_label": "home",
          "size": "full",
          "mount_point": "/home"
        }
      ]
    }
  ]
}
```

方案中定义了方案名称、内存大小、引导方式、虚拟磁盘位置、Dockerfile位置、共享文件夹、磁盘分区布局等信息。方案文档详见 [docs/scheme.md](docs/scheme.md) ，里面介绍了每个字段的意义



接下来构建虚拟磁盘

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm build
```

会创建虚拟磁盘到 $HOME/.cache/qvmm/debian （方案中 path 字段的值）



然后创建一个虚拟机

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm create vm1
```



列出刚刚创建的虚拟机

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm list
```



启动它

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm run vm1
```



登录它

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm ssh vm1
```



如果 ssh 无法连接成功，可能是里面 systemd 卡在某一步导致，可 vnc 连接进去，tty 里登录调试

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm vnc vm1
```



登录进虚拟机后，可看到被方案配置的挂载点、共享目录，进行自己想要的工作

```shell
# 在 vm1 中执行

# 查看分区
df
# 可看到第二个磁盘 /vdb1 被挂载到 /home，它是被持久化的

# 列出共享文件夹里的文件，可看到被映射为主机的家目录
ls /mnt
```



使用完毕后，正常关闭虚拟机

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm stop vm1
# 该命令等价于 ssh 连进虚拟机并执行 poweroff

# 看看关闭了没有
SCHEME=~/qvmm/debian/scheme.json ./qvmm list
```



如果虚拟机无法正常关机，可强制结束 qemu 进行

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm kill vm1
# 该命令等价于虚拟机的强制关机
```



如果 Dockerfile 或方案文件有更改，则可直接再次执行 build 操作，启动后虚拟机中家目录不会丢失（因为在方案中被配置为数据盘的挂载点）

除非手动清空数据盘

```shell
SCHEME=~/qvmm/debian/scheme.json ./qvmm clear vm1
```



当然，可以用 create 创建多个虚拟机实例 vm2 vm3 等或用自己喜欢的名称

更多用法详见 ./qvmm --help



接下来，尝试编写自己的 Dockerfile 和方案文件吧！

该项目下有许多样例方案文件可参考

```shell
ls examples/schemes/*.json
```

可直接尝试

```shell
export SCHEME=./examples/schemes/vm_scheme_example.json
./qvmm build
./qvmm create vm1
./qvmm list
./qvmm run vm1
./qvmm vnc vm1  # 该样例为 busybox 的虚拟机镜像，没有 ssh 服务所以只能通过 vnc
./qvmm kill vm1
./qvmm list
./qvmm remove vm1
./qvmm list
```



## 最佳实践

在虚拟机的维护上，只需编写 Dockerfile 和 [json方案文件](docs/scheme.md)，可将这两个文件提交到自己的项目仓库里维护

SCHEME 是环境变量，用于指定虚拟机配置方案的 json 文件的位置，为方便使用可将它 export 到当前 shell 中

实际开发中可能需要编写多个不同的配置方案，灵活设置 SCHEME 的指向即可，也可写一个简单的包装脚本第一行 export 写死来免去每次要指定环境变量的操作



## 更多调试命令

**端口转发**

ssh 的参数是

```shell
./qvmm ssh <vm name> <command> <ssh flags>...
```

可进行在虚拟机内快速执行命令、ssh 端口转发等操作，例如

```shell
export SCHEME=~/qvmm/debian/scheme.json

# 虚拟机内执行命令
./qvmm ssh vm1 'busybox ip addr show ens5'

# 本地监听 8800 转发到虚拟机内 127.0.0.1:80
./qvmm ssh vm1 '' -L 0.0.0.0:8800:127.0.0.1:80
```



**远程 vnc**

```shell
# 将 vnc 端口转发到本机的 3333 端口（依赖本机装有 nginx，前台阻塞，ctrl+c 即可关闭转发）
./qvmm vncp vm1 0.0.0.0:3333

# 用 realvnc 的 viewer 连接
vncviewer 0.0.0.0:3333
```



**复制文件到虚拟机**

```shell
./qvmm scp <vm name> <source>... <target>
```

虚拟机的 host 用 root@127.0.0.1 表示，例如复制 /etc/hosts 文件到 box1 的家目录

```shell
./qvmm scp vm1 /etc/hosts root@127.0.0.1:~
```

sftp

```shell
./qvmm sftp vm1
```



**查看 qemu 的参数**

在虚拟机已经运行时，可查看已执行的 qemu 的命令行参数

```shell
./qvmm cmdline vm1
```

在虚拟机未运行时，可查看将会传递给 qemu 的命令行参数

```shell
./qvmm run -p vm1
```

qemu 前台执行（方便测试引导问题、内核问题、systemd 某个服务启动错误）

```shell
./qvmm run -f vm1
```

**串口调试（SSH 连不上时优先）**

当 ssh 无法连接且你又不方便用图形界面时，推荐优先把控制台重定向到串口并读取串口输出：

```shell
export SCHEME=~/qvmm/debian/scheme.json

# 不修改 scheme，强制 console=ttyS0
./qvmm run -s vm1

# 读取串口输出，判断卡在 initramfs / systemd / 网络 / sshd
./qvmm ser vm1
```

详见 ./qvmm run -h
