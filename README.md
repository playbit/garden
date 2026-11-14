# Garden

A clean-slate operating system for aarch64 in which every app is a hardware
virtual machine, the kernel is capability-based, the whole desktop is a
queryable graph, and the software is written by AI tools for people who are
both its users and its developers.

Build and run on a Mac:

```sh
brew install llvm lld make
gmake
./run.sh _build/tests/hello.bin
```

- Build one app after that, in a fraction of a second, with `tools/build-app.sh tests/hello.c` or, for a program in the app language, `tools/build-app.sh tests.hello.main`; `gmake` is for Garden itself
- Run work-in-progress GUI compositor with `./run.sh compositor=0 gpu=2 display=800x600 _build/apps/compositor.g.bin _build/tests/rects.bin _build/apps/gpu.bin` (`compositor=0` means "give cell #0 the capability to control displays", `gpu=2` "cell #2 is the GPU's cell, which the compositor draws with")
- Run display framebuffer test with `./run.sh compositor=0 frames=3 _build/tests/framebuffer.bin`, which writes its first frames to `_build/frames/`

Note: [AGENTS.md section 4](AGENTS.md#4-building-and-running) has the details and the build dependencies):

## clangd

Enable clangd support with `touch .clangd && gmake`
(the Makefile will update it with the template `tools/clangd.yaml`)
