FROM alpine:latest

# 源
RUN sed -i 's/dl-cdn.alpinelinux.org/mirrors.ustc.edu.cn/g' /etc/apk/repositories
RUN apk update

# 安装内核
RUN apk add linux-virt kmod bash

# 复制内核
RUN cp /boot/vmlinuz-virt /boot/vmlinuz

