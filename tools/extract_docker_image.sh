#!/bin/bash
set -e

main(){
  # $1 docker image tag
  # $2 destination dir
  
  local tag="$1"
  local dest_dir="$2"
  
  # check image
  docker image inspect "$tag" > /dev/null
  
  # extra files
  local container
  container="tmp_container_$(date '+%F-%H-%M-%S-%N')"
  docker container create --name "$container" "$tag" ''
  mkdir -p "$dest_dir"
  docker container export "$container" | tar xf - -C "$dest_dir"
  docker container rm "$container"
}

main "$@"

