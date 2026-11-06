# Garden

A clean-slate operating system for aarch64 in which every app is a hardware
virtual machine, the kernel is capability-based, the whole desktop is a
queryable graph, and the software is written by AI tools for people who are
both its users and its developers.

- [idea.md](idea.md): the design and the plan.
- [AGENTS.md](AGENTS.md): how to work on it. Normative.
- [docs/concurrency.md](docs/concurrency.md): the invariants that keep cells
  movable between machines.
- [docs/m1.md](docs/m1.md): the next milestone.
- [docs/measurements.md](docs/measurements.md): the numbers.

Status: M0 is done (one cell, one ring, five operations, measured). M1 is
under way: our own Linux kernel and initramfs boot on the Mac under
Virtualization.framework with `sv` as init (step 2); the cells move onto
that image next (step 3).

Build on a Mac with Homebrew LLVM. The cells still run in the `garden` Lima
VM until step 3:

```sh
./build.sh                                                 # everything, on the Mac
_build/vzrun _build/linux/Image _build/initramfs.cpio "console=hvc0" 1024 4   # boot the Garden image
tools/lima-up.sh                                           # create or start the VM
limactl shell garden -- ./_build/sv apps/hello/hello.bin   # run a cell there
```

## clangd

Enable clangd support with `touch .clangd && ./build.sh`
(build.sh will update it with the template `tools/clangd.yaml`)
