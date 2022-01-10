FROM ubuntu:20.04

# 源
RUN printf 'deb http://mirrors.bfsu.edu.cn/ubuntu focal main restricted universe multiverse\ndeb http://mirrors.bfsu.edu.cn/ubuntu/ focal-updates main restricted universe multiverse\ndeb http://mirrors.bfsu.edu.cn/ubuntu/ focal-backports main restricted universe multiverse\ndeb http://mirrors.bfsu.edu.cn/ubuntu/ focal-security main restricted universe multiverse\n' > /etc/apt/sources.list && \
    printf 'APT::Install-Recommends "false";\nAPT::Install-Suggests "false";\n' > /etc/apt/apt.conf.d/no-recommends-suggests && \
    apt-get update && apt-get install -y ca-certificates && apt-get clean && rm -rf /var/lib/apt/lists/* && \
    sed -i 's/http:/https:/g' /etc/apt/sources.list

RUN apt-get update

# 安装内核
RUN apt-get install -y linux-modules-5.14.0-1013-oem

# 复制内核
RUN mv /boot/vmlinuz /boot/vmlinuz-s && \
    cp /boot/vmlinuz-s /boot/vmlinuz

