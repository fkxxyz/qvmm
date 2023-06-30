FROM archlinux:latest

RUN printf 'Server = https://mirrors.ustc.edu.cn/archlinux/$repo/os/$arch\n' >/etc/pacman.d/mirrorlist
RUN pacman -Sy

# 安装基础系统
RUN pacman -Syu --noconfirm busybox kmod systemd systemd-sysvcompat networkmanager openssh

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
    systemctl enable NetworkManager && \
    systemctl enable sshd && \
    true

