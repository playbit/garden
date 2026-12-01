# Garden

Garden is a substrate for software: a clean-slate operating system for
aarch64 on which people make everything from an "OS" of their own to
full-screen games and little apps, mostly by asking an AI, and pass what
they made to each other by a hash.

## The idea

- **Every program runs as a cell**, an isolated EL0 process whose
  mappings the supervisor controls. A running Garden is an **instance**, virtualized or on hardware,
  and an instance is a tree of running cells under a small
  capability-based supervisor, `sv`.
- **A substrate, not a desktop with apps on it.** Garden's compositor
  and its home are programs like any other, and a person's own can take
  their place:
  [Historical PR 89](https://playbit.garden/historical/pr89.md) is an
  experiment that does: a desktop in the look of Mac OS 9, its
  applications cells of their own.
- **Source and data are an account's, not a computer's.** The source
  graph and a person's data are associated with their user account, so
  the source of a cell can be changed on one instance and its running
  cell reloaded on another machine.
- **The source graph is global.** The data of a leaf of it is an
  immutable blob, identified by its content hash. All source is public
  but not indexed: its hash reveals it.
- **Software is passed on by a hash.** I make something as a cell and
  send a friend the hash of its program. They choose "Add by hash...",
  enter it, and their account's index includes the cell I made and
  everything it depends on.
- **Built for AI tools, by AI tools.** The people who use Garden are the
  people who make its software. What is on screen is a graph of typed
  records that an agent reads without a screenshot, and the source is
  read and changed by name.
- **Ours to the foundation.** Freestanding C and assembly, no libc and
  no third-party code in the supervisor, the cell runtime or a cell, and
  an app language made for it.

[docs/project.md](docs/project.md) is the vision in full, the design and
the plan. [AGENTS.md](AGENTS.md) is how to work on Garden.

## Where it stands

Garden boots on a Mac with Apple silicon, as a VM under
Virtualization.framework, and runs cells that talk over capabilities,
keep persistent memory in a store of its own, draw with WebGPU through a
compositor written in the app language, and are driven by an agent over
MCP. An instance holds its source as a graph in its store, and two
instances joined by `garden link` keep their graphs, and the key-value
stores of their programs, in step.

Not there yet: accounts, a graph beyond the instances that are joined,
and "Add by hash..." have no design; building a program inside an
instance and replacing a running cell with its new build are the next
steps of the source graph's plan; and hardware, the Raspberry Pi 5, has
a milestone of its own. The table in docs/project.md, "The vision", says
for each part of the idea what is built.

## Build and run

On an Apple silicon Mac running macOS 27 or later:

```sh
brew install llvm lld make gnu-sed
gmake
./run.sh _build/tests/hello.bin
```

- Build one app after that, in a fraction of a second, with `tools/build-app.sh tests/hello.c` or, for a program in the app language, `tools/build-app.sh tests.hello.main`; `gmake` is for Garden itself
- Run work-in-progress GUI compositor with `./run.sh compositor=0 gpu=2 display=800x600 _build/apps/compositor.g.bin _build/tests/rects.bin _build/apps/gpu.bin` (`compositor=0` means "give cell #0 the capability to control displays", `gpu=2` "cell #2 is the GPU's cell, which the compositor draws with")
- Run display framebuffer test with `./run.sh compositor=0 frames=3 _build/tests/framebuffer.bin`, which writes its first frames to `_build/frames/`

See the [build dependencies and run recipes](docs/running.md) for other setups.

## Where to read

| document | what it holds |
|---|---|
| [Historical pull requests](https://playbit.garden/historical/pr.md) | decisions and review context from the original Garden repository |
| [docs/project.md](docs/project.md) | the vision, the architecture, the decisions and the milestones |
| [docs/source.md](docs/source.md) | the source graph, boot by hash and apps |
| [G primer](docs/lang-primer.md) · [language spec](docs/lang.md) | writing a G program and looking up the full rules |
| [Access point protocol](ap/protocol.md) · [Garden client](ap/guest.md) | the open wire protocol, interoperability vectors and client integration |
| [docs/store.md](docs/store.md) | what is on the disk, byte for byte |
| [docs/concurrency.md](docs/concurrency.md) | many cores, and what keeps cells and data movable between machines |
| [docs/m1.md](docs/m1.md) to [docs/m7.md](docs/m7.md) | each milestone's specification |
| [docs/measurements/README.md](docs/measurements/README.md) | what things cost now |

## clangd

Enable clangd support with `touch .clangd && gmake`
(the Makefile will update it with the template `tools/clangd.yaml`)
