# Garden

Garden is a substrate for software: a clean-slate operating system for
aarch64 on which people make everything from an "OS" of their own to
full-screen games and little apps, mostly by asking an AI, and pass what
they made to each other by a hash.

## The idea

- **You can replace the desktop.** Home and the compositor are programs written in
  Garden’s own language, G. They use the same display and input mechanisms available
  to other programs. An early experiment replaced the compositor with a Mac OS
  9-style desktop. [Historical PR 89](https://playbit.garden/historical/pr89.md)
- **Programs run in cells.** A cell is an isolated, single-threaded aarch64 process.
  Bedrock, Garden’s kernel, controls its memory mappings. Capabilities let cells
  exchange messages, share memory and use devices. Bedrock and the cell runtime
  are written in freestanding C and assembly.
- **Source is part of a running Garden.** An instance keeps G definitions in a
  versioned source graph. You can browse and edit a function by name. Its source
  hash identifies a particular version and the definitions it depends on, so someone
  else can fetch the same program and build it.
- **People and agents can work on the same system.** Home lets a person explore the
  source and running cells. The CLI and MCP server let an agent inspect the scene as
  typed records, send input, and read or change the source by name.

The goal is to share software by sending someone its hash, and to take your own
source and data with you when you change machines. [Project design](docs/project.md)
· [Working on Garden](AGENTS.md)

## Project status

Garden boots on Apple silicon in a Linux VM under Virtualization.framework. Home and
the compositor draw through WebGPU. You can edit a G program, restart it under
the same label and keep its persistent heap and store. A small local system can
also boot from the source hash of its G root function.
[Boot a local G system](docs/running.md#boot-a-local-g-system)

The web host runs aarch64 Garden cells in Chromium with WebGPU and WebAssembly
JSPI. The browser demo opens Home with Garden’s source graph on a fresh disk.
Changes last until you reload or power off.
[Try Garden in your browser](https://playbit.garden/garden/)

Two instances on one Mac running the replicator can synchronize their source
graphs and matching program stores with `garden link`. A configured access point
lets instances on the same Playbit account sync vault items marked for that
account. People on separate accounts can use it to share a program by hash.
Once you fetch and pin the source, you can build and run it with the author
offline. Garden builds it locally with the native G compiler. [Sharing a program](docs/sharing.md)

The [Raspberry Pi 5 trials](docs/running.md#raspberry-pi-5) boot Garden
on hardware with a RAM or persistent store. See the [shared board guide](docs/pi5.md)
for Ethernet control, UART and the KVM. Choose headless `tests/hello`, the Touch
Display 2 test, or an experimental Home desktop with local V3D rendering.
Syncing an account’s full source index across machines is planned.
[Milestones](docs/project.md#6-milestones-after-m0)

## Build and run

On an Apple silicon Mac with macOS 27 or later and the Xcode Command Line Tools
installed, run these commands from the checkout. Use matching Homebrew versions of
LLVM and LLD.

```sh
brew install llvm lld make
gmake
./run.sh
```

`./run.sh` opens Home with the filesystem and leaves the instance running.
Home uses the on-device model for chat when its weights are in the store.
On a fresh disk, Home uses Claude Code if it’s installed on the Mac.
[Running the model locally](docs/llm_plan.md#trying-it)

On the first boot from a checkout, import the G sources into that instance.
You can then select **Source → main** in Home or inspect a definition from
the shell.

```sh
_build/garden src import src
_build/garden src list main
_build/garden src show main tests.hello.main
```

The graph stays on the instance’s disk across reboots. Import again after editing
files in `src/`, or run `_build/garden src export src` to copy edits from the graph
back to the checkout. Stop the instance with `_build/garden halt` before starting a
standalone demo.

The next two are tests, which `gmake` leaves out. Build them first:

```sh
tools/build-app.sh tests.text_wave.main
tools/build-app.sh tests.world_text.main
```

**Animated type.** Each letter in “Waveform” changes weight independently. Press
Space to switch between one and sixteen specimens, or Escape to quit.

```sh
./run.sh display=800x600 incognito=1 compositor=0 gpu=1 \
    _build/tests/text_wave.g.bin _build/apps/gpu.g.bin
```

**The EXIT room.** Walk with W/S, strafe with A/D and turn with Q/E. Press Space to
slide the door open, then walk through it.

```sh
./run.sh display=800x600 incognito=1 compositor=0 gpu=1 \
    _build/tests/world_text.g.bin _build/apps/gpu.g.bin
```

**The compositor.** Run the rectangles, clipping and image test below, or substitute
`_build/tests/slide.bin` to watch the compositor animate a rectangle and scroll a
clipped list.

```sh
./run.sh display=800x600 incognito=1 compositor=0 gpu=2 \
    _build/apps/compositor.g.bin _build/tests/rects.bin _build/apps/gpu.g.bin
```

Role numbers are zero-based positions in the list of binaries. In the compositor
example, the first cell owns the display and the third serves the GPU. `incognito=1`
gives each demo a disposable copy of the disk.

After the first full build, use `tools/build-app.sh tests/hello.c` to rebuild one
C app, or `tools/build-app.sh tests.hello.main` to rebuild one G program.
[Build dependencies and more run recipes](docs/running.md)

## Where to read

| document | what it holds |
|---|---|
| [Historical pull requests](https://playbit.garden/historical/pr.md) | decisions and review context from the original Garden repository |
| [docs/project.md](docs/project.md) | the vision, the architecture, the decisions and the milestones |
| [docs/source.md](docs/source.md) | the source graph, boot by hash and apps |
| [G primer](docs/lang-primer.md) · [language spec](docs/lang.md) | writing a G program and looking up the full rules |
| [Home and the UI kit](docs/home.md) · [The scene](docs/scene.md) | building an app interface and drawing it on the desktop |
| [Access point protocol](ap/protocol.md) · [Garden client](ap/guest.md) | the open wire protocol, interoperability vectors and client integration |
| [docs/store.md](docs/store.md) | what is on the disk, byte for byte |
| [docs/concurrency.md](docs/concurrency.md) | many cores, and what keeps cells and data movable between machines |

## clangd

Enable clangd support with `touch .clangd && gmake`
(the Makefile will update it with the template `tools/clangd.yaml`)
