FROM alpine:latest

RUN sed -i 's/dl-cdn.alpinelinux.org/mirrors.cqu.edu.cn/g' /etc/apk/repositories
RUN apk update

RUN apk add iproute2
