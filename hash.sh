#!/bin/bash
set -e

cmd_custom() {
  # 将哈希写入哈希（如果哈希没更新则不写入）
  # $1 data hash file  用来标记哈希是否被更新的哈希文件
  # $2 哈希
  local data_hash="$1"
  local new_hash="$2"

  # 比较新旧 hash，相同则跳过
  local old_hash
  old_hash="$(cat "$data_hash" 2>/dev/null)" || true
  if [ "$old_hash" == "$new_hash" ] ; then
    return
  fi

  # 写入新 hash
  install -Dm644 /dev/stdin "$data_hash" <<< "$new_hash"
}

cmd_file() {
  # 将文件写入哈希（如果文件没更新则不写入）
  # $1 data hash file  用来标记文件是否被更新的哈希文件
  # $@ files
  local data_hash="$1"
  shift

  # 比较新旧 hash，相同则跳过
  local old_hash
  old_hash="$(cat "$data_hash" 2>/dev/null)" || true
  local new_hash
  new_hash="$(
    md5sum "$@" | md5sum | cut -c-32
  )"
  if [ "$old_hash" == "$new_hash" ] ; then
    return
  fi

  # 写入新 hash
  install -Dm644 /dev/stdin "$data_hash" <<< "$new_hash"
}

cmd_image() {
  # 将镜像写入哈希（如果镜像没更新则不写入）
  # $1 data hash file  用来标记镜像是否被更新的哈希文件
  # $@ image tags
  local data_hash="$1"
  shift

  # 比较新旧 hash，相同则跳过
  local old_hash
  old_hash="$(cat "$data_hash" 2>/dev/null)" || true
  local new_hash
  new_hash="$(
    docker image inspect "$@" | jq -r '.[].Id' | md5sum | cut -c-32
  )"
  if [ "$old_hash" == "$new_hash" ] ; then
    return
  fi

  # 写入新 hash
  install -Dm644 /dev/stdin "$data_hash" <<< "$new_hash"
}

cmd_help(){
  printf 'Usage: %s COMMAND
Generate the hash file required by the makefile

Commands:
  image <hash file> <images>...     image hash
  file <hash file> <files>...       file hash
  custom <hash file> <md5sum>       directly md5

  help
' "$0"
}

main(){
  local cmd="$1"
  shift 2>/dev/null || true
  [ "$cmd" == "" ] && cmd=help  # default command
  [ "$cmd" == "-h" ] || [ "$cmd" == "--help" ] && cmd=help
  if ! type "cmd_$cmd" >/dev/null 2>&1; then
    cmd_help
    return 1
  fi
  cmd_$cmd "$@"
}

main "$@"

