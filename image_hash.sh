#!/bin/bash
set -e

main() {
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

main "$@"

