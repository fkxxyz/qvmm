FROM alpine:latest

RUN sed -i 's/dl-cdn.alpinelinux.org/mirrors.bfsu.edu.cn/g' /etc/apk/repositories
RUN apk update

RUN apk add acct alpine-base e2fsprogs openssh-server openssh-client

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
    sed -i 's/#PermitRootLogin .*/PermitRootLogin yes/g' /etc/ssh/sshd_config && \
    true

