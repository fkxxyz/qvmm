FROM alpine:latest

RUN sed -i 's/dl-cdn.alpinelinux.org/mirrors.ustc.edu.cn/g' /etc/apk/repositories
RUN apk update

RUN apk add kmod-openrc acct alpine-base e2fsprogs openssh-server openssh-client

RUN \
    for service in \
      urandom \
      syslog \
      networking \
      bootmisc \
      swap \
      sysctl \
      hostname \
      hwclock \
      loadkmap \
      modules \
    ;do rc-update add $service boot; done && \
    for service in \
      mdev \
      dmesg \
      devfs \
      hwdrivers \
    ;do rc-update add $service sysinit; done && \
    for service in \
      killprocs \
      mount-ro \
      savecache \
    ;do rc-update add $service shutdown; done && \
    for service in \
      crond \
      acpid \
      sshd \
    ;do rc-update add $service default; done && \
    true

RUN \
    printf 'root:root' | chpasswd && \
    printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\n\nauto eth1\niface eth1 inet dhcp\n' | \
      install -Dm644 /dev/stdin /etc/network/interfaces && \
    sed -i 's/#PermitRootLogin .*/PermitRootLogin yes/g' /etc/ssh/sshd_config && \
    true

