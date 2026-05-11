#!/bin/bash
set -e

SHELLDIR="$(dirname "$(readlink -f "$0")")"
ROOTDIR="$(readlink -f "$SHELLDIR/../..")"


cmd_list() {
  # 列出所有支持的内核 id
  # shellcheck disable=SC2012
  ls -1 "$ROOTDIR/assets/kernel" | sed -nE '/.+\.Dockerfile/{s/(.+)\.Dockerfile/\1/g;p}'
}


# Resolve kernel Dockerfile path mode.
#
# When scheme.kernel is a Dockerfile path, we support:
#   - absolute paths starting with '/'
#   - relative paths starting with './' (relative to $SCHEMEDIR)
# Both forms allow shell-style env expansion.
#
# Outputs two lines to stdout:
#   <dockerfile_abs_path>
#   <context_dir>
resolve_kernel_dockerfile() {
  local raw="$1"
  [ "$raw" ] || return 1

  # Expand env vars (same style used in legacy scheme parsing).
  local expanded
  expanded="$(eval "printf '%s' \"$raw\"")"

  case "$expanded" in
    /*)
      ;;
    ./*)
      if [ ! "${SCHEMEDIR:-}" ]; then
        echo "SCHEMEDIR is not set; cannot resolve relative kernel Dockerfile: $raw" >&2
        return 1
      fi
      expanded="$SCHEMEDIR/${expanded#./}"
      ;;
    *)
      return 2
      ;;
  esac

  local dockerfile
  dockerfile="$(readlink -f "$expanded")" || return 1
  if [ ! -f "$dockerfile" ]; then
    echo "Kernel Dockerfile not found: $dockerfile" >&2
    return 1
  fi
  local context_dir
  context_dir="$(dirname "$dockerfile")"
  printf '%s\n%s\n' "$dockerfile" "$context_dir"
}

sanitize_tag_component() {
  # Docker tag component safe-ish mapping (lowercase, replace unsafe with '-')
  # We keep it simple to avoid depending on non-POSIX tools.
  local s="$1"
  s="${s,,}"
  s="${s//\//-}"
  s="${s//:/-}"
  s="${s// /-}"
  s="${s//\t/-}"
  s="${s//\n/-}"
  printf '%s' "$s"
}

cmd_image() {
  # 创建镜像
  # $1 id
  # $@ 额外 docker build 参数
  local id="$1"
  [ "$id" ] || return 1
  shift 1

  # Path mode: id is a Dockerfile path.
  local dockerfile context_dir
  if out="$(resolve_kernel_dockerfile "$id")"; then
    dockerfile="$(sed -n '1p' <<<"$out")"
    context_dir="$(sed -n '2p' <<<"$out")"
    local tag_id
    tag_id="dockerfile-$(sanitize_tag_component "$dockerfile")"
    local kernel_image_tag="qemu-kernel/$tag_id:latest"
    docker image build -t "$kernel_image_tag" "$@" -f "$dockerfile" "$context_dir"
    return 0
  else
    rc=$?
    if [ "$rc" -ne 2 ]; then
      return "$rc"
    fi
  fi

  # ID mode: built-in providers under assets/kernel.
  if [ ! -f "${ROOTDIR}/assets/kernel/${id}.Dockerfile" ]; then
    echo "Unsupported kernel: $id" >&2
    return 1
  fi
  local kernel_image_tag="qemu-kernel/$id:latest"
  docker image build -t "$kernel_image_tag" "$@" - < "${ROOTDIR}/assets/kernel/${id}.Dockerfile"
}

cmd_fetch() {
  # 拉取内核
  # $1 id
  # $2 目的内核位置
  # $3 目的模块位置
  # $@ 额外 docker build 参数
  local id="$1"
  local dest_kernel="$2"
  local dest_modules="$3"
  [ "$id" ] || return 1
  [ "$dest_kernel" ] || return 1
  [ "$dest_modules" ] || return 1
  shift 3
  if [ -e "$dest_modules" ]; then
    echo "Already exists: $dest_modules" >&2
    return 1
  fi

  # 创建镜像
  cmd_image "$id" "$@"

  # 从镜像中复制出内核和模块
  local kernel_image_tag
  if out="$(resolve_kernel_dockerfile "$id")"; then
    local dockerfile
    dockerfile="$(sed -n '1p' <<<"$out")"
    kernel_image_tag="qemu-kernel/dockerfile-$(sanitize_tag_component "$dockerfile"):latest"
  else
    kernel_image_tag="qemu-kernel/$id:latest"
  fi
  local container
  container="qemu_vm_tmp_container_$(date '+%F-%H-%M-%S-%N')"
  docker container create --name "$container" "$kernel_image_tag" ''
  install -Dm644 /dev/null "$dest_kernel"
  if ! docker container cp "${container}:/boot/vmlinuz" "$dest_kernel"; then
    echo "Missing /boot/vmlinuz in kernel image: $kernel_image_tag" >&2
    docker container rm "$container" >/dev/null 2>&1 || true
    return 1
  fi

  # Strict validation: docker cp may copy a symlink without its target.
  # Enforce extracted kernel is a non-empty regular file.
  if [ ! -f "$dest_kernel" ]; then
    echo "Invalid extracted kernel: expected regular file (not symlink): $dest_kernel" >&2
    docker container rm "$container" >/dev/null 2>&1 || true
    return 1
  fi
  if [ ! -s "$dest_kernel" ]; then
    echo "Extracted kernel is empty: $dest_kernel" >&2
    docker container rm "$container" >/dev/null 2>&1 || true
    return 1
  fi
  install -dm755 "$dest_modules" && rm -r "$dest_modules"
  if ! docker container cp "${container}:/lib/modules" "$dest_modules"; then
    echo "Missing /lib/modules in kernel image: $kernel_image_tag" >&2
    docker container rm "$container" >/dev/null 2>&1 || true
    return 1
  fi
  docker container rm "$container"
}

cmd_get_modules(){
  # 安装内核模块到 rootfs
  # $1 id
  # $2 目标 rootfs
  # $* 模块名（会安装所有的 "/<module name>.ko"）
  local id="$1"
  local rootfs="$2"
  [ "$id" ] || return 1
  [ "$rootfs" ] || return 1
  shift 2
  local modules=("$@")

  # 创建镜像
  cmd_image "$id"

  # 创建容器
  local kernel_image_tag
  if out="$(resolve_kernel_dockerfile "$id")"; then
    local dockerfile
    dockerfile="$(sed -n '1p' <<<"$out")"
    kernel_image_tag="qemu-kernel/dockerfile-$(sanitize_tag_component "$dockerfile"):latest"
  else
    kernel_image_tag="qemu-kernel/$id:latest"
  fi
  local container
  container="qemu_vm_tmp_container_$(date '+%F-%H-%M-%S-%N')"
  docker container run --name "$container" "$kernel_image_tag" bash -c '
    add_module() {
      local module="$1"
      local field value IFS dep
      while IFS=":= " read -r -d "" field value; do
        case "$field" in
            filename)
                if [[ "$value" = /* ]]; then
                    modpaths["$module"]="$value"
                fi
                ;;
            depends)
                IFS="," read -r -a deps <<< "$value"
                for dep in "${deps[@]}"; do
                  add_module "$dep"
                done
                ;;
            softdep)
                read -ra softdeps <<<"$value"
                for module in "${softdeps[@]}"; do
                    [[ $module == *: ]] && continue
                    add_module "$module"
                done
                ;;
        esac
      done < <(modinfo -k "$kernel_version" -0 "$module" 2>/dev/null)
    }

    declare -A modpaths
    kernel_version="$(ls -1 "/lib/modules" | head -1)"
    for m in "$@"; do
      add_module "$m"
    done

    for mod in "${!modpaths[@]}"; do
      install -Dm644 "${modpaths[$mod]}" "/boot/modules${modpaths[$mod]:12}"
    done
  ' '' "$@"
  mkdir -p "$rootfs/lib"
  docker container cp "$container:/boot/modules" "$rootfs/lib"
  docker container rm "$container"
}

cmd_help(){
  printf 'Usage: %s COMMAND
linux kernel downloader.

Commands:
  list                  list supported kernels'"'"' id

  fetch <kernel_id> <dest_kernel_path> <dest_module_path> <docker_build_args>...
  get_modules <kernel_id> <dest_rootfs> <modules>...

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
