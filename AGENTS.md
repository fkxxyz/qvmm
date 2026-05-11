# qvmm - Agent Guidelines

## What This Project Does

qvmm is a Bash-based wrapper around QEMU that turns a Dockerfile (or an installer script) plus a JSON “scheme” into bootable qcow2 disks, then runs and manages multiple VM instances with consistent networking, port forwarding, and host folder sharing.

## Key Entry Points

- `./qvmm`: repo-root compatibility wrapper (recommended when working in this repo).
- `bin/qvmm`: executable entrypoint.
- `src/qvmm/main.sh`: Stage 2 internal entrypoint (dispatch + module loading).
- `src/qvmm/legacy/`: legacy monolith kept for compatibility during extraction.
- `docs/scheme.md`: authoritative documentation of the scheme JSON fields.
- `libexec/qvmm/boot.sh`, `libexec/qvmm/kernel_fetcher.sh`, `libexec/qvmm/initramfs.sh`: kernel + initramfs build pipeline (Docker-based).

## Project Reality (Non-obvious Constraints)

- **Do not run `./qvmm` as root.** The script rejects root execution for almost all commands (only `mkfs` and `fsck0` are allowed). Privileged operations are routed through `libexec/qvmm/sudo.sh`.
- **`SCHEME` is required for almost everything.** Many commands fail early if `$SCHEME` is unset or the file does not exist.
- qvmm relies on **Docker + privileged helpers** (via `libexec/qvmm/sudo.sh`) to perform host-side mounting, `qemu-nbd`, `modprobe nbd`, etc. Expect failures if Docker cannot run privileged containers.

## Repo Layout (High-signal)

- `qvmm` — repo-root wrapper that delegates to `bin/qvmm`
- `bin/qvmm` — CLI entrypoint
- `src/qvmm/` — Stage 2 module tree (dispatch, libs, extracted commands)
  - `src/qvmm/legacy/` — legacy monolith kept as a compatibility layer
- `assets/` — provider assets and static inputs
  - `assets/kernel/*.Dockerfile` — kernel provider images
  - `assets/boot/*.sh` — initramfs boot configs consumed by `boot.sh`
  - `assets/rootfs/*.Dockerfile` — rootfs provider Dockerfiles (examples/tests)
  - `assets/grub/grub.cfg` — GRUB template
- `examples/schemes/` — example scheme JSON files
- `docs/` — user-facing documentation (including scheme contract)
- `tools/efivar.py` — UEFI NVRAM variable tooling used by `run` / `efivar`

## How qvmm Works (Mental Model)

1. **`build`** reads the scheme, (optionally) builds a Docker image, creates system qcow2 disks, partitions/formats them via `qemu-nbd`, installs rootfs (Docker export and/or `installer` command), then applies optional `config` and writes `fstab` + SSH keys.
2. **`create`** creates an instance directory: `$VM_PATH/vm-<name>`.
3. **`run`** creates per-VM overlay snapshots for system disks, creates data disks if needed, sets up networking, optional UEFI NVRAM, host sharing (9p or virtiofs), and launches `qemu-system-x86_64`.
4. **Management** commands inspect running QEMU processes by scheme UUID, and use unix sockets in the VM directory for VNC/monitor/serial/parallel connections.

## Scheme Details That Matter in Code

When modifying scheme behavior, note these implementation couplings:

- `boot: kernel|legacy|uefi` controls whether the host loads `vmlinuz/initramfs.img` directly, or the VM boots from disk with optional GRUB.
- `disks[].system: true` disks are treated as **rebuildable system disks**; instance overlays are deleted on rebuild/restore/modify.
- `virtiofs: true` switches host sharing from QEMU `-virtfs` (9p) to **virtiofsd** with per-share logs in `vm-*/.virtiofs-*.log`.
- `hostfwd` defaults to `{"ssh":":22"}` if absent; runtime host ports are dynamically allocated and printed by `list`.

## Debugging & Observability (Project-specific)

- Prefer these before changing QEMU args:
  - `./qvmm run -p <vm>`: print the exact QEMU command line.
  - `./qvmm cmdline <vm>`: show the cmdline of a running VM (from `/proc/<pid>/cmdline`).
  - `./qvmm run -f <vm>`: foreground mode (useful for boot/kernel/systemd issues).
- First-choice workflow for boot/SSH issues (especially in non-interactive environments):
  1. `./qvmm run -p <vm>`: print the exact QEMU command line and confirm `-append`, disks, and hostfwd.
  2. Prefer serial-first debugging, but **use a real TTY**. If you don't have one, start a detached `tmux` session and run serial mode there (this is the preferred approach):
     - `tmux new -d -s qvmm-debug "SCHEME=... ./qvmm run -s <vm>"`
     - `tmux capture-pane -pt qvmm-debug -S -200` to grab logs
     - `tmux send-keys -t qvmm-debug "<cmd>" Enter` to interact
  3. Only after serial logs point to a concrete root cause should you change the scheme/Dockerfile and rebuild.
- Console routing gotchas (important when using `-s`):
  - `./qvmm ser <vm>` attaches to the VM directory socket `vm-*/.serial` and expects a real TTY; in non-interactive environments it may fail (e.g. `tcgetattr ... Inappropriate ioctl for device`). Prefer a real terminal / `tmux` for interactive debugging.
  - When `console=ttyS0` is enabled, the active Linux console may show up in the `./qvmm run -s <vm>` pane (QEMU stdio-backed serial) rather than via `vm-*/.serial`. If `ser` is blank but `run -s` shows logs, treat the `run` pane as the interactive console.
  - If systemd blocks on mounts/devices, it often times out into emergency mode; avoid killing the VM too early—use the emergency shell to inspect `/etc/fstab`, `lsblk/blkid`, and `journalctl -xb`.
  - If you must inspect `.serial`/`.monitor` sockets directly (e.g. via `socat`), treat it as a fallback when TTY/tmux is unavailable.
- When `run` fails in background mode, check:
  - `vm-*/qemu.log` and `vm-*/qemu.exit`.
  - For virtiofs: `vm-*/.virtiofs-<id>.log` printed on failure with exit code.
- If SSH cannot connect but the VM seems running, use `vnc` and check console output; this is explicitly expected for systemd stalls.

## UEFI / NVRAM Gotchas

- UEFI mode maintains per-VM `nvram.fd`. `./qvmm run` validates it via `efivar.py` and may refuse to continue if it is invalid.
- If device ordering changes, qvmm may delete the `BootOrder` EFI variable to force a clean boot order.

## Networking Notes

- Default mode uses QEMU user networking (`-netdev user,...`) with hostfwd rules; host ports are chosen from a free-port scan starting at **12282**.
- Optional scheme `network.*` creates a named Docker bridge plus a tap device per VM and runs a DHCP server container (`networkboot/dhcpd`).

## Making Changes Safely (For Agents)

- Keep changes localized to the relevant command function in `qvmm` (e.g. `cmd_build`, `cmd_run`, `parse_hostfwd`).
- For disk/mount logic, understand `libexec/qvmm/safe_nbd_device_mounter.sh` and the “disconnect_all then connect” pattern; changes here can cause device leaks.
- If you change scheme semantics, update `scheme.md` accordingly (it is the user-facing contract).
