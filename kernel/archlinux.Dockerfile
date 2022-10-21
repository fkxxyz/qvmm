FROM archlinux:latest

# 源
RUN printf 'Server = https://mirrors.ustc.edu.cn/archlinux/$repo/os/$arch\n' >/etc/pacman.d/mirrorlist
RUN pacman -Sy

# 安装内核
RUN pacman -Sy --noconfirm linux kmod

# 复制内核
RUN cp /boot/vmlinuz-linux /boot/vmlinuz

