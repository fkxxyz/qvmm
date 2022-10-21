FROM ubuntu:20.04

RUN printf 'deb [trusted=yes] http://mirrors.ustc.edu.cn/ubuntu focal main restricted universe multiverse\ndeb [trusted=yes] http://mirrors.ustc.edu.cn/ubuntu/ focal-updates main restricted universe multiverse\ndeb [trusted=yes] http://mirrors.ustc.edu.cn/ubuntu/ focal-backports main restricted universe multiverse\ndeb [trusted=yes] http://mirrors.ustc.edu.cn/ubuntu/ focal-security main restricted universe multiverse\n' > /etc/apt/sources.list && \
    printf 'APT::Install-Recommends "false";\nAPT::Install-Suggests "false";\n' > /etc/apt/apt.conf.d/no-recommends-suggests && \
    apt-get update && apt-get install -y ca-certificates && apt-get clean && rm -rf /var/lib/apt/lists/* && \
    sed -i 's/http:/https:/g' /etc/apt/sources.list

RUN apt-get update

# 安装基础系统
RUN apt-get install -y busybox kmod systemd systemd-sysv ifupdown network-manager openssh-client openssh-server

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
    # 网络配置
    systemctl disable NetworkManager && \
    printf '[Match]\nName=enp0s2\n\n[Network]\nDHCP=yes\n' > /etc/systemd/network/eth.network && \
    printf '[Match]\nName=enp0s3\n\n[Network]\nDHCP=yes\n' > /etc/systemd/network/eth1.network && \
    systemctl enable systemd-networkd systemd-resolved && \
    ln -sf /var/run/systemd/resolve/resolv.conf /etc/resolv.conf.override && \
    # 设置自启
    systemctl enable ssh && \
    true

