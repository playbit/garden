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
being planned.

Build and run, on a Mac with Homebrew LLVM. The host supervisor needs Linux
with KVM, which for now is the `garden` Lima VM:

```sh
./build.sh                                             # cell images, on the Mac
tools/lima-up.sh                                       # create or start the VM
limactl shell garden -- ./build.sh                     # everything, in the VM
limactl shell garden -- ./_build/sv apps/hello/hello.bin
```

## clangd

Enable clangd support with `touch .clangd && ./build.sh`
(build.sh will update it with the template `tools/clangd.yaml`)
