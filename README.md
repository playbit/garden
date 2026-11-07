# Garden

A clean-slate operating system for aarch64 in which every app is a hardware
virtual machine, the kernel is capability-based, the whole desktop is a
queryable graph, and the software is written by AI tools for people who are
both its users and its developers.

Build and run on a Mac:

```sh
brew install llvm
./build.sh
./run.sh _build/apps/hello.bin
```

Note: [AGENTS.md section 4](AGENTS.md#4-building-and-running) has the details and the build dependencies):

## clangd

Enable clangd support with `touch .clangd && ./build.sh`
(build.sh will update it with the template `tools/clangd.yaml`)
