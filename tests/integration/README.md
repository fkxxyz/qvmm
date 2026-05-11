# Integration tests

These are end-to-end integration tests for **qvmm**.

## Dependencies

The integration suite **requires**:

- `bats` (bats-core)
- `docker`
- `qemu-system-x86_64`, `qemu-img`, `qemu-nbd`
- `jq`
- `socat` (used by `qvmm stop` via QEMU monitor)
- `/dev/kvm` available (KVM acceleration)

On Arch Linux (example):

```bash
sudo pacman -S --noconfirm bats socat qemu-full jq docker
```

## Run

From repo root:

```bash
./tests/integration/run.bash
```

By default, tests use the dedicated scheme:

- `vm_scheme_it_alpine.json`

  (now located at `examples/schemes/vm_scheme_it_alpine.json`)

It builds a minimal Alpine rootfs via Docker, boots with `boot=kernel`, then verifies SSH access.
