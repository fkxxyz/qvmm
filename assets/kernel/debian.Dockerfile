FROM debian:sid-slim

# 源
RUN rm -rf /etc/apt/sources.list.d && \
    printf 'deb [trusted=yes] http://mirrors.ustc.edu.cn/debian sid main contrib non-free\n' > /etc/apt/sources.list && \
    printf 'APT::Install-Recommends "false";\nAPT::Install-Suggests "false";\n' > /etc/apt/apt.conf.d/no-recommends-suggests && \
    apt-get -o "Acquire::https::Verify-Peer=false" update && \
    apt-get -o "Acquire::https::Verify-Peer=false" install -y ca-certificates && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/* && \
    sed -i 's/http:/https:/g' /etc/apt/sources.list

RUN apt-get update

# 安装内核
RUN apt-get install -y linux-image-amd64 kmod

# 复制内核
RUN cp /vmlinuz /boot/vmlinuz

