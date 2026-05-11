# qvmm - Agent 指南

## 本项目做什么

qvmm 是一个基于 Bash 的 QEMU 封装器：它将 Dockerfile（或安装脚本）加上一个 JSON “scheme” 转换为可引导的 qcow2 磁盘，然后运行并管理多个 VM 实例，并提供一致的网络、端口转发和主机文件夹共享。

## 关键入口

- `./qvmm`: 仓库根目录兼容 wrapper（在本仓库内工作时推荐使用）。
- `bin/qvmm`: 可执行入口。
- `src/qvmm/main.sh`: Stage 2 内部入口（dispatch + 模块加载）。
- `src/qvmm/legacy/`: 为兼容保留的 legacy monolith（用于渐进抽取）。
- `docs/scheme.md`: scheme JSON 字段的权威文档。
- `libexec/qvmm/boot.sh`, `libexec/qvmm/kernel_fetcher.sh`, `libexec/qvmm/initramfs.sh`: 内核 + initramfs 构建流水线（基于 Docker）。

## 项目现实情况（不明显的约束）

- **不要以 root 身份运行 `./qvmm`。** 该脚本会拒绝以 root 执行几乎所有命令（只允许 `mkfs` 和 `fsck0`）。需要特权的操作会通过 `libexec/qvmm/sudo.sh` 转发。
- **几乎所有操作都需要 `SCHEME`。** 如果 `$SCHEME` 未设置或文件不存在，许多命令会在早期直接失败。
- qvmm 依赖 **Docker + 特权辅助工具**（通过 `libexec/qvmm/sudo.sh`）来执行主机侧挂载、`qemu-nbd`、`modprobe nbd` 等操作。如果 Docker 无法运行特权容器，预计会失败。

## 仓库结构（高信号）

- `qvmm` — 仓库根目录 wrapper，转发到 `bin/qvmm`
- `bin/qvmm` — CLI 入口
- `src/qvmm/` — Stage 2 模块树（dispatch、libs、已抽取的 commands）
  - `src/qvmm/legacy/` — 为兼容保留的 legacy monolith
- `assets/` — provider 资源与静态输入
  - `assets/kernel/*.Dockerfile` — kernel provider 镜像
  - `assets/boot/*.sh` — `boot.sh` 使用的 initramfs 启动配置
  - `assets/rootfs/*.Dockerfile` — rootfs provider Dockerfile（示例/测试）
  - `assets/grub/grub.cfg` — GRUB 模板
- `examples/schemes/` — scheme JSON 示例文件
- `docs/` — 面向用户的文档（包括 scheme 契约）
- `tools/efivar.py` — UEFI NVRAM 变量工具（供 `run` / `efivar` 使用）

## qvmm 如何工作（心智模型）

1. **`build`** 读取 scheme，（可选）构建 Docker 镜像，创建系统 qcow2 磁盘，通过 `qemu-nbd` 对其分区/格式化，安装 rootfs（Docker export 和/或 `installer` 命令），然后应用可选的 `config`，并写入 `fstab` + SSH keys。
2. **`create`** 创建一个实例目录：`$VM_PATH/vm-<name>`。
3. **`run`** 为每个 VM 的系统磁盘创建 overlay 快照，按需创建数据盘，配置网络、可选的 UEFI NVRAM、主机共享（9p 或 virtiofs），并启动 `qemu-system-x86_64`。
4. **Management** 命令通过 scheme UUID 检查正在运行的 QEMU 进程，并使用 VM 目录中的 unix socket 来提供 VNC/monitor/serial/parallel 连接。

## 在代码中很重要的 Scheme 细节

在修改 scheme 行为时，请注意这些实现层面的耦合关系：

- `boot: kernel|legacy|uefi` 用于控制主机是否直接加载 `vmlinuz/initramfs.img`，或让 VM 从磁盘启动（可选 GRUB）。
- `disks[].system: true` 的磁盘被视为**可重建的系统盘**；在 rebuild/restore/modify 时会删除实例 overlay。
- `virtiofs: true` 会将主机共享从 QEMU `-virtfs`（9p）切换到 **virtiofsd**，并在 `vm-*/.virtiofs-*.log` 中为每个 share 记录日志。
- 如果未提供 `hostfwd`，默认值为 `{"ssh":":22"}`；运行时主机端口会动态分配并由 `list` 打印。

## 调试与可观测性（项目特定）

- 在修改 QEMU 参数之前，优先使用这些方式：
  - `./qvmm run -p <vm>`: 打印精确的 QEMU 命令行。
  - `./qvmm cmdline <vm>`: 显示正在运行的 VM 的 cmdline（来自 `/proc/<pid>/cmdline`）。
  - `./qvmm run -f <vm>`: 前台模式（对 boot/kernel/systemd 问题很有用）。
- 启动/SSH 问题的首选工作流（尤其是在非交互环境中）：
  1. `./qvmm run -p <vm>`：先打印 QEMU 实际命令行，确认 `-append`、磁盘与 hostfwd 是否正确。
  2. 串口优先（serial-first），但**务必使用真实 TTY**。如果你手头没有真实 TTY，优先启动一个 detached 的 `tmux` 会话并在其中运行串口模式（这是推荐做法）：
     - `tmux new -d -s qvmm-debug "SCHEME=... ./qvmm run -s <vm>"`
     - `tmux capture-pane -pt qvmm-debug -S -200` 抓取日志
     - `tmux send-keys -t qvmm-debug "<cmd>" Enter` 进行交互
  3. 只有当串口日志指向明确根因后，再去改 scheme/Dockerfile 并 rebuild。
- 控制台路由易踩坑（使用 `-s` 时尤其重要）：
  - `./qvmm ser <vm>` 会连接 VM 目录下的 `vm-*/.serial` socket，并且依赖真实 TTY；在非交互环境中可能失败（例如 `tcgetattr ... Inappropriate ioctl for device`）。交互式调试优先使用真实终端 / `tmux`。
  - 当启用 `console=ttyS0` 时，Linux 的“活动控制台”可能显示在 `./qvmm run -s <vm>` 的 pane（QEMU stdio-backed serial）里，而不是通过 `vm-*/.serial`。如果 `ser` 为空但 `run -s` 有日志，请把 `run` pane 当作交互控制台。
  - 如果 systemd 卡在挂载/设备等待上，通常会在超时后进入 emergency mode；不要过早 kill VM——在 emergency shell 中检查 `/etc/fstab`、`lsblk/blkid`、`journalctl -xb`。
  - 如果你不得不直接检查 `.serial`/`.monitor` socket（例如用 `socat`），请把它当作在缺少 TTY/tmux 时的 fallback。
- 当 `run` 在后台模式失败时，检查：
  - `vm-*/qemu.log` 和 `vm-*/qemu.exit`。
  - 对 virtiofs：失败时会打印 `vm-*/.virtiofs-<id>.log` 以及退出码。
- 如果 SSH 无法连接但 VM 似乎在运行，使用 `vnc` 并检查控制台输出；对 systemd 卡住的情况，这是明确预期的排查路径。

## UEFI / NVRAM 注意事项

- UEFI 模式会为每个 VM 维护 `nvram.fd`。`./qvmm run` 会通过 `efivar.py` 验证它，若无效可能会拒绝继续。
- 如果设备顺序发生变化，qvmm 可能会删除 `BootOrder` EFI 变量，以强制生成干净的启动顺序。

## 网络说明

- 默认模式使用 QEMU 用户态网络（`-netdev user,...`）并带 hostfwd 规则；主机端口从 **12282** 起进行空闲端口扫描选择。
- 可选 scheme `network.*` 会创建一个具名 Docker bridge，并为每个 VM 创建一个 tap 设备，同时运行一个 DHCP 服务器容器（`networkboot/dhcpd`）。

## 安全地修改（给 Agents）

- 将改动尽量局部化到 `qvmm` 中对应的命令函数（例如 `cmd_build`, `cmd_run`, `parse_hostfwd`）。
- 对于磁盘/挂载逻辑，理解 `libexec/qvmm/safe_nbd_device_mounter.sh` 以及“disconnect_all 然后 connect”的模式；这里的改动可能导致设备泄漏。
- 如果你更改了 scheme 语义，请同步更新 `scheme.md`（它是面向用户的契约）。
