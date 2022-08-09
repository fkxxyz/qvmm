#!/bin/bash
set -e


cmd_docker_sudo() {
  docker run --rm --init --net=host --privileged --cap-add=all -v /:/opt busybox:latest chroot /opt bash -c "cd '$(pwd)' && \"\${@}\"" '' "$@"
}

cmd_docker_sudo_i() {
  docker run --rm -i --init --net=host --privileged --cap-add=all -v /:/opt busybox:latest chroot /opt bash -c "cd '$(pwd)' && \"\${@}\"" '' "$@"
}

cmd_docker_sudo_it() {
  docker run --rm -it --init --net=host --privileged --cap-add=all -v /:/opt busybox:latest chroot /opt bash -c "cd '$(pwd)' && \"\${@}\"" '' "$@"
}

cmd_docker_systemd_run_sudo() {
  docker run --rm --init --net=host --privileged --cap-add=all -v /:/opt busybox:latest \
    chroot /opt \
    systemd-run --wait -tq --uid=0 --gid=0 --working-directory="$(pwd)" \
    systemd-run --scope -q --working-directory="$(pwd)" \
    "$@"
}

cmd_help(){
  printf 'Usage: %s COMMAND

Commands:
  docker_sudo
  docker_sudo_i
  docker_systemd_run_sudo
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

