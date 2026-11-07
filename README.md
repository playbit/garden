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

Status: M0 and M1 are done. The Garden image, our own Linux kernel and an
initramfs with `sv` as init, boots on the Mac under Virtualization.framework
and runs cells with capabilities, Memory objects, Channels, a round-robin
scheduler and a blocking `WAIT`, all measured (docs/measurements.md). M2,
persistence, is next.

Build and run on a Mac with Homebrew LLVM (AGENTS.md section 4 has the
details and the build dependencies):

```sh
./build.sh
./run.sh _build/apps/hello.bin
```

## clangd

Enable clangd support with `touch .clangd && ./build.sh`
(build.sh will update it with the template `tools/clangd.yaml`)
