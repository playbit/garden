Garden is a substrate for software: a clean-slate operating system for
aarch64 on which people make everything from an "OS" of their own to
full-screen games and little apps. Every app is a hardware virtual machine,
the kernel is capability-based like the Playbit runtime, the source of what
runs is a graph of immutable parts named by their content hash, global and
no one computer's, the whole desktop is a queryable graph, and the software
is written by AI tools for people who are both its users and its developers.
Read [docs/project.md](docs/project.md) first. It is the vision, the design
and the plan; this file is how to work on it. [docs/concurrency.md](docs/concurrency.md) holds the invariants
that keep cells movable between machines; M1 and later must respect them.

This codebase is yours: what it's for and how it's built are your call,
and you'll keep building on it. Merge repeated code (section 2.3 says
when) and fix the problems you find near your work, each as a change of
its own (section 3, item 2): its own commit, named in the PR description.
Ownership is not a reason to add. A test or a document that the change in
hand does not need is a cost someone keeps paying: add a test by section
3, item 4, and documentation only for what the change made untrue or new.
What the system is for is written in [docs/project.md](docs/project.md);
to change that, change it there, in a change of its own.

> **Delete superseded unreleased shapes.** Nothing is released yet, so there
> are no compatibility obligations. When a shape (an op, a struct, a layout, a
> script) is superseded, remove it and its tests, docs and constants in the
> same change. Do not keep aliases, fallbacks or migration code for abandoned
> shapes. The exception is data a person has stored: once persistent objects
> exist (M2), their on-disk formats get a written compatibility contract before
> anyone keeps data in them. That contract is [docs/store.md](docs/store.md).

## 1) Project overview

The system is a host **supervisor** (`sv`) that owns **cells**: one hardware VM
per app, running at EL1 with its own stage-1 page tables, talking to `sv` only
through shared-memory rings and a doorbell. Capabilities, memory objects,
channels, the scene graph and persistence all live in `sv`. The host is Linux
with KVM today; the design keeps that behind a thin layer so it can be replaced.

Three words are kept apart. A **program** is what runs: in the app language a
function and what it reaches, named by its code hash, and in C a source file.
A **binary** is a program compiled. An app's is the flat file `sv` copies to a
cell's RAM base, `_build/apps/<name>.bin`, named by the SHA-256 of its bytes;
`sv`, the init of a boot slot and the Mac's tools (`vzrun`, `garden`, `lang`)
have binaries too. A **cell** is an app's binary running. A binary is never
called an image: the Garden image is the kernel and its initramfs, the store
image is the disk, and an image in the scene graph is a picture.

Two more words are the vision's (docs/project.md, "The vision"). An
**instance** is one running Garden, virtualized or on hardware: one `sv`,
its store and the tree of cells it runs. An **account** is what a person's
source and data are associated with, in place of a computer; nothing built
knows an account yet, and what is built toward it is two instances kept in
step. Garden's compositor and its home are programs on the substrate, not
the substrate: a change that serves only them belongs in them, and `sv`,
the cell runtime and the language are built for a person's own "OS", game
or app as much.

Everything at the foundation is ours: freestanding C and assembly, no libc, no
third-party code. Interfaces are not code: Linux UAPI headers, the Arm
Architecture Reference Manual and the KVM API document are fine to read and
mirror. The toolchain (clang, lld, llvm-objcopy) is a build dependency, not
part of the system. One thing beside the foundation is not ours: Dawn, the
WebGPU implementation, which `vzrun` links on the Mac as a prebuilt package
(docs/project.md decisions 6 and 10; docs/m7.md 2). No line of it is in `sv`,
in the cell runtime or in a cell, and none may be. And one thing that is
not code: the kit's font, `src/ui/font.g`, is the glyphs of Departure
Mono, a typeface under the SIL Open Font License, drawn at one size by
`tools/ui-assets/`, where its licence is; it stands in until Garden
draws text of its own (docs/home.md 5 and decision 8).

Repository layout:

```
cell/sys.h             the ABI between sv and cells, single source of truth
sv/                   host supervisor (Linux/KVM); sv/linux.h is its syscall layer
host/macos/           the Mac's side, built into Garden.app: vzrun, the
                      Virtualization.framework runner, which is the app's
                      executable, GardenVM (docs/vzrun.md), and under cli/ garden,
                      which boots instances, speaks the agent port,
                      serves MCP and is the agent service that answers
                      Home's threads beside every instance it boots
                      (docs/m6.md 7); skill/ is the skill for agents
                      outside, which the bundle holds and the app by
                      itself links ~/.agents/skills/garden to;
                      package.sh makes the
                      app that runs by itself, with a kernel, a loader
                      and a first disk in it (docs/vzrun.md 9), and
                      notarize.sh signs and notarizes that app for
                      other Macs
cell/                 cell runtime linked into every app; cell/sys.h is the
                      interface between sv and cells, single source of truth
apps/<name>.c         the cells the system runs, one source file each, each
                      a flat binary: init, the gateway, the GPU's
                      cell, the replicator and the source cell, the
                      graph and lang's compiler in a cell, its records
                      cell/source.h
tests/<name>.c        the tests, benchmarks and acceptance demos, the same:
                      the binary is _build/tests/<name>.bin
src/                  the source tree of the app language (docs/lang.md 2): a
                      file is a namespace: its comment, then its definitions
                      in the order their author gave them; src/prelude.g,
                      the root's, is the prelude
src/apps/<name>.g     apps in the app language: the program apps.<name>.main,
                      compiled to C by lang build; the binary is
                      _build/apps/<name>.g.bin: apps.compositor, the
                      compositor, which draws with the GPU (docs/m7.md 7),
                      and apps.home with src/apps/home/, Garden Home
                      (docs/home.md): what is on screen when nothing else
                      is; src/scene.g is a compositor client's side of the
                      protocol, the messages, the ring of node records and
                      the runtime's font; src/ui.g with src/ui/ is the kit a
                      window is described with, its font and its icons;
                      src/gateway.g is the home's side of the gateway
src/tests/<name>.g    the tests and examples in the app language, the same:
                      the program tests.<name>.main, the binary
                      _build/tests/<name>.g.bin
lang/                 the app language's compiler, a Mac tool (docs/lang.md),
                      and the source graph (lang/graph.c, docs/source.md
                      4); the source cell links both, with lang/cell/,
                      the few functions of a C library they call there
lib/                  code built into more than one program: lib/sha256.c,
                      the content address, into sv and the apps' side of
                      the cell runtime; lib/kv.c, the key-value store
                      (docs/kv.md), into the cell runtime, the source
                      graph's lang and the Mac test lib/test/kv_test.c,
                      which the Makefile runs; lib/ostore.c, the store of
                      format version 3 (lib/ostore.h, docs/store.md), into
                      sv, which keeps its store with it (sv/store.c), and
                      the Mac test lib/test/ostore_test.c; lib/schema.c,
                      a persistent root's schema and the walk over two
                      (docs/store.md), into the cell runtime, lang and
                      the Mac test lib/test/schema_test.c; and
                      lib/civil.c, a day as a date, into the cell
                      runtime and lang
Makefile              builds everything; nothing else builds Garden itself
docs/                 maintained documentation and measurements
tools/                scripts and procedures; tools/agent-code-review.md is how a
                      change is reviewed, tools/build-app.sh builds one app
tools/ui-assets/      the tool, run by hand, that writes src/ui/font.g and
                      src/ui/icons.g from a font file and the icons' sheet
deps/dawn/            the Dawn package vzrun links: build.sh makes one, from
                      Dawn at a pin and the patches beside it, package names
                      the one make fetches (docs/m7.md 2)
```

## 2) Engineering principles (normative)

These are implementation constraints, not suggestions.

### 2.1 KISS

- Prefer straight-line control flow over cleverness. No metaprogramming, no
  macro DSLs, no X-macros unless a table is the only honest representation.
- Prefer explicit `switch` on an enum and typed structs over dynamic behavior.
- Keep error paths obvious and localized.

### 2.2 YAGNI

- Do not add ops, flags, config, command-line arguments or features without a
  concrete caller in the same change.
- No speculative abstractions. The layer that hides KVM exists because docs/project.md
  names a second host; nothing else gets a layer until it has two users.
- Unsupported paths are explicit: return a negative error or terminate with a
  message. Never a silent no-op.

### 2.3 DRY and the rule of three

- Duplicate small local logic when it preserves clarity.
- Extract shared helpers only after the third repetition of a stable pattern.
- `cell/sys.h` is the one shared thing by design. Both `sv` and the cell
  runtime include it; neither redefines anything in it.

### 2.4 Fail fast, explicit errors

- `sv` treats everything it reads from a cell as untrusted input: bounds-check
  every IPA, validate every op, reject unknown flags, never trust a length.
- A bug in `sv` terminates `sv` with a message. A bug in a cell terminates
  that cell with a printed fault record. Neither continues in a broken state.
- Never silently broaden what a cell can do.

### 2.5 Measurement is part of the work

- Any change on the cell-to-`sv` path (ring, doorbell, exit handling, MMU
  setup) is measured with `tests/hello` before and after, and the numbers go in
  an entry of their own, a new file under `docs/measurements/`, with machine,
  kernel, host page size and whether the host was nested.
  [docs/measurements/README.md](docs/measurements/README.md) says how an
  entry is written and holds the current numbers: replace the row a change
  moved. Read the entry a citation names, never the whole directory.
- Never label an unmeasured path as fast. Never relax a budget silently.

### 2.6 Tiger Style

The supervisor and the cell runtime follow TigerBeetle's
[TIGER_STYLE](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md),
which builds on NASA/JPL's "The Power of Ten". The rules, as they apply here:

- **Tiers.** Tier A: `abi/`, `sv/`, `cell/` (a violated invariant means a cell
  escapes, data is corrupted, or authority is bypassed). Tier B: the `Makefile`,
  `docs/`, tooling. Tier C and exempt: `apps/`, `tests/` and examples; write those
  in plain idiomatic code without assertions or limits added just to satisfy this
  section.
- **Simple, explicit control flow.** No recursion. Every loop has an obvious
  bound. No function longer than about 70 lines.
- **Fixed limits, static allocation.** Every queue, table and buffer in `sv`
  and `cell` has a compile-time maximum. Allocate at startup; no allocation in
  steady state on the cell-to-`sv` path.
- **Assert.** Assert preconditions and postconditions. Pair assertions across
  a boundary (what the writer guaranteed, what the reader checks). An
  assertion failure terminates; it is never caught.
- **Handle every error.** Every syscall and ioctl result is checked. There is
  no `unwrap` in C; do not reinvent one with a macro that ignores results.
- **No undefined behavior as a feature.** `-Wall -Wextra -Werror`. Build with
  UBSan and ASan whenever process mode exists.
- **Names and sizes.** Sizes in bytes unless the name says otherwise. Fixed
  width integers everywhere. No implicit narrowing.

## 3) Agent workflow (required)

1. **Read before write.** Read `docs/project.md`, `cell/sys.h` and the code you are
   changing before editing. Read the relevant Arm ARM or KVM API section
   before touching MMU, exception or KVM code; cite the section in a comment.
2. **Scope.** One concern per change. Name the milestone (M0, M1, ...) and the
   acceptance criterion the change serves. No mixed feature + refactor + infra
   patches.
3. **Minimal patch.** Apply KISS, YAGNI and the rule of three explicitly.
4. **Test.** The test is running it: build, run `tests/hello` on the Garden
   image (`make` then `./run.sh _build/tests/hello.bin`; and on the Pi
   when available), check the acceptance criteria in docs/project.md.
   Add a test only when the confidence gained justifies its ongoing cost; a
   deliberate-fault app is a test, a unit-test framework is not (yet). Remove
   obsolete tests when removing behavior. Do not add tests whose only purpose
   is to keep deleted code absent.
5. **Incremental.** The program works at every step. A change that leaves
   `make` or `tests/hello` broken is not done.
6. **Version control.**
   - Commit messages state what changed and why in plain language.
   - Put the URI of the agent chat used for the change in every PR
     description as inline code.
   - Before committing, `make` passes with `-Werror` and `tests/hello`
     runs. Before pushing or opening a PR, every failure is fixed.
   - Serialize git index writes: never run `git add`, `git commit`, `git rm`,
     `git mv` or similar in parallel.
7. **Diagrams.** Include Mermaid diagrams in design documents and PR
   descriptions whenever there is a mechanism to explain: memory maps,
   protocols, exit handling, state transitions. Keep them consistent with the
   prose and update them when the design changes. Use `#59;` instead of `;`
   in edge labels.
8. **Keep task records local.** Do not commit run logs, benchmark dumps,
   screenshots or other execution artifacts unless asked. Summarize results
   in an entry under `docs/measurements/` (numbers, their method and what
   they mean) or the PR description (everything else: what a run printed,
   the transcript of a behaviour, the suite run again). A change that
   measured nothing adds no entry. Check the staged diff for artifacts
   before committing.
9. **High blast radius.** `cell/sys.h`, the guest memory map, the exception
   vectors, the MMU setup and anything that decides what a cell may touch are
   high blast radius. Flag changes to them clearly in the PR description with
   links to the exact lines, and ask for human review.
10. **Screenshots.** Once there is a compositor, include before/after
    screenshots for any change to what is drawn.
11. **Review.** "Review the changes in your branch" and "review PR 123" mean
    the procedure in [tools/agent-code-review.md](tools/agent-code-review.md):
    an adversarial review of the diff in Find and Refute passes, reported
    with `file:line`, a failure scenario and a verdict, posted on the PR as a
    comment, nothing approved and nothing fixed by the reviewer. A change you
    wrote yourself you do not review: the procedure has an independent agent
    review it and you address what it finds, and that loop runs after you
    open any PR with code changes.

    Findings also reach you as a GitHub review on the PR, a person's or
    an agent's, each comment a thread. When you have addressed one, the
    fix pushed or the finding rejected with evidence, reply on its thread
    with what became of it and mark the thread resolved, in the same
    round (the procedure's section 3, "Findings posted on the PR", has
    the commands). A commit message that names the finding is not enough:
    the person reads an open thread as not addressed and a resolved one
    as done. So every thread you addressed is resolved, and one that
    still waits, on the rest of a fix or on a decision, stays open with a
    reply that says what remains.

    Three labels say where a PR stands, and a PR has at most one of
    them. While a review of it runs, yours of someone else's PR or the
    loop on your own, the PR has `IN REVIEW` in place of the other two
    (`gh pr edit <number> --remove-label "READY,ISSUES" --add-label "IN REVIEW"`).
    A reviewer of someone else's PR takes `IN REVIEW` off when its review
    is posted. A review that posted a finding leaves the PR with `ISSUES`
    and without `READY`
    (`gh pr edit <number> --remove-label "IN REVIEW,READY" --add-label ISSUES`);
    one that posted none puts back the label the PR had before. `ISSUES`
    is the PR's author's to exchange for `READY`, by addressing every
    finding of the review, each thread answered and resolved. Fixes are
    a code change, whose head the loop reviews under `IN REVIEW` in
    place of `ISSUES`; where no head needs a review, `ISSUES` goes
    straight to `READY`
    (`gh pr edit <number> --remove-label ISSUES --add-label READY`).
    When the loop has finished with nothing actionable left and no thread
    on the PR open, the review is complete: take `IN REVIEW` off and add
    `READY`
    (`gh pr edit <number> --remove-label "IN REVIEW" --add-label READY`).
    A PR that needs no review, one without code changes or one whose
    review the procedure lets you skip, never has `IN REVIEW` and gets
    `READY` when you open it. `IN REVIEW` tells the person that a review
    is running and the PR may still change; `ISSUES` that a review found
    issues its author has yet to address; `READY` that your part is done
    and the PR is theirs to look at. A review that stops incomplete, or
    with a finding that waits on a decision, leaves the PR without
    `READY`, with `ISSUES` while a thread of a posted review is open and
    with no label otherwise, and a code change you push after `READY`
    reopens the review and puts `IN REVIEW` back in its place.
12. **Remove what the work no longer needs.** When a step is complete,
    delete what you created only to do it: notes, spike write-ups, the
    plan of a finished milestone. First lift the facts that still hold
    into the permanent documents; the rest lives in git history and the
    PR description. Documentation on main says what is true now, with
    two exceptions: a plan stays while its milestone is being built,
    and `docs/measurements/` keeps every entry.
13. **Say what you are doing.** When a person is following the session,
    say in a line what you're about to do before you start, and give
    brief updates while you work. When your output goes to another
    agent (you were started as a subagent or a reviewer), skip both.
    Either way, close with a short recap that stands on its own (what
    you found, what you did, and what's next), so a reader who only
    sees the last message has the full picture.

## 4) Building and running

Everything builds on macOS with Homebrew LLVM: the cell binaries for
`aarch64-unknown-none-elf`, `sv` as a static `aarch64-linux-gnu` binary
that includes no host headers (`sv/kvm_abi.h` and `sv/linux.h` mirror what it
needs from the Linux UAPI), and the Garden image they run on: a Linux kernel
built from pristine stable sources with our own configuration, and an
initramfs with `sv` as `/init`. Only running needs `/dev/kvm`: the Garden
image under Virtualization.framework on the Mac, with nested virtualization,
or a Raspberry Pi 5 natively later. Apps are written and compiled on the
Mac; nothing compiles on the OS itself for now. There is no distribution
anywhere: no packages, no init system, no shell inside the image.

- **Mac (M3 or later, macOS 27 or later).** The dev loop is two commands:
  `make` builds everything, and `./run.sh _build/tests/hello.bin` boots
  the image with this repository shared over virtio-fs as `garden` and has
  `sv` run the binaries from the share (`tools/run.sh` does both). A run ends
  when `sv` powers the VM off, and the result of a run is what was printed:
  `_build/vzrun` exits 0 whenever the guest powered off and does not parse
  the console.
  - `linux/build.sh` builds the kernel (`_build/linux/Image`) from the
    stable tarball with `linux/garden.config` on top of `tinyconfig`, on a
    case-sensitive volume it creates under `_build/`. `make` runs it
    when the kernel is missing or the configuration changed, writes
    `_build/initramfs.cpio` (`sv` as `/init`, the binaries under `/apps` and `/tests`, the
    `/garden` and `/proc` mount points, a static `/dev/console`; `sv` mounts
    devtmpfs on `/dev` for every other node, and proc on `/proc`, where
    it reads what memory the machine has left), creates the sparse store image
    `_build/store.img`, 16 GiB, when it is missing (deleting it wipes the
    store; a store of format version 2, from before the store's step 2
    of docs/store_plan.md, `sv` refuses with a message naming the
    version, and it goes the same way) and
    builds `_build/Garden.app`, the Mac's programs in one app bundle:
    the runner, `vzrun`, is the bundle's executable, so that `garden
    boot` can launch it as the person would, under the name `GardenVM`,
    which is what a list of the Mac's processes shows, and `garden` is
    beside it in `Contents/MacOS`, with `_build/vzrun` and
    `_build/garden` links to the two, and `lang` too, built without
    `_build/lang`'s sanitizers, for the app by itself (below). The first build downloads 160 MB and takes about
    a minute; after that the kernel is a no-op unless its configuration
    changes.
  - Boot by hand: `_build/vzrun <Image> <initramfs.cpio> "<command line>"
    <MiB> <CPUs> [share=<directory>] [disk=<image>] [gpu=1] [display=<W>x<H>]`.
    `display=` shows a window of that size in points, whose picture is
    what a cell draws on the window's WebGPU surface, and needs `gpu=1`,
    the GPU port and the ring (docs/vzrun.md 2).
    The shipped form, with no share:
    `_build/vzrun _build/linux/Image _build/initramfs.cpio "console=hvc0 thp_anon=2M:always driver_async_probe=virtio-pci srcutree.convert_to_big=1 -- /tests/hello.bin" 2048 4 disk=_build/store.img`.
    `thp_anon=2M:always` gives `sv`'s pools huge pages, so that a cell's
    first touch of a block is one nested fault instead of 512
    (linux/garden.config, the last section).
    `driver_async_probe=virtio-pci` has the kernel probe the virtio
    devices side by side, which starts `sv` at about 25 ms where one
    after another took 65 (docs/measurements/virtio-probe.md); a line without it boots the same, later.
    `srcutree.convert_to_big=1` has the kernel call back a thread that
    waits for an SRCU grace period from the CPU it asked on, where it
    otherwise calls back from CPU 0, after whatever thread runs there
    sleeps: KVM waits for one whenever a memslot is set, which a cell's
    start and every mapping do under `sv`'s lock. It is one half of
    what takes most of that wait away; the other is `sv`'s, the call
    made at real-time priority and the thread back on the default
    policy once it gives the lock up (sv/vm_kvm.c, `memslot_set`):
    with both a start waited 0.5 ms or more for its RAM's memslot one
    time in sixty while three trees of cells grew, where it was one in
    six, and a memslot is set in 17 us for 43; since the step back
    waits after the lock, a memslot call holds it 0.5 ms or more in
    two of 4,438; a line without the word runs the same with the wait
    for CPU 0 (docs/measurements/memslot-wait.md and hold-realtime.md).
    Binary paths go after `--`, which the kernel passes to init verbatim;
    `share=garden` before it makes `sv` mount the share at `/garden` first.
    `sv` opens the store at `/dev/vda` and refuses to run without it.
    `vzrun` adds `time=host` to the line and always attaches the time
    port: the guest has no clock that knows the time, so `sv` asks
    `vzrun` for the Mac's time and zone, steps the kernel's clock to the
    answer before any cell runs, prints `sv: time: the host's, ...`, and
    asks again whenever `vzrun` says the Mac woke or its clock or zone
    changed, and each minute (docs/time.md).
    A line with binaries is a test run. A line with none boots a **root**
    out of the store's boot space (docs/store.md, "The boot space"): an
    `sv`, an init and the line of hashes init starts the roles from, in
    three slots, current, good and trial. `sv` prints its own hash as
    the first line, boots current, counting an attempt while its root
    is not the one good holds, or good after two attempts current was
    not declared good in (current still, when good holds no root), or
    the slot `system=<root>` names; executes the slot's `sv`, written to the root
    file system, when it is not itself; and starts the slot's init. A
    HALT with restart, which init asks for when a root is activated, and
    the end of the init of a current not yet declared good while good
    holds another root, end the run and have
    `sv` execute itself with no binary instead of powering off: a restart
    without a reboot of the VM. A run that made a GPU ring (`gpu=`, or a
    root's `gpu=<hash>`) first has `vzrun` give the ring back, on a port
    of the console device that only `sv` holds, and powers off instead,
    saying so, when `vzrun` does not within two seconds (docs/m7.md 4).
    `sv` refuses with a message and powers
    off when there is no root to boot, when no slot holds the root
    `system=` names, when a slot fails a check, saying which, and when
    a word means nothing on its line: `first=`, a role word, `fork=`,
    `snapshot=`, `refuse=` or `discard=` with no binary, `system=` or
    `slot=` with binaries.
  - Nested virtualization must be available to Virtualization.framework;
    `vzrun` refuses with a message when it is not. That is a machine
    problem, not a code problem.
  - The console shows the kernel's last two lines before init, `Freeing
    unused kernel memory` and `Run /init as init process`, and rarely a
    few before them: the kernel's console comes up while it waits for
    the probes, and the virtio console drops the earlier backlog. It
    never shows the kernel's own power-off line; `sv`'s lines always
    arrive. The kernel has no console yet when it opens one for init,
    so `sv` opens `/dev/console` itself (sv/main.c, `console_open`).
  - A run whose `sv` has not asked for the time ten seconds after the
    VM started is ended by `vzrun`, with `agent=1` as well: `vzrun: sv
    has not asked for the time 10 s after the VM started: the guest
    stalled before sv was up, and the run is ended (docs/vzrun.md 8)`,
    status 3. `vzrun` knows that `sv` is not up, not why. When that
    line is all a boot printed, not a line of the kernel's before it,
    ask the Mac's log, with the command of docs/vzrun.md 8. With
    `VirtioConsoleDevice: Cannot transmit data for closed port id 0.`
    there at the boot's time, Virtualization.framework refused the
    kernel's first bytes and the kernel waits for them for ever, which
    happened to three of 4,242 VMs in a morning, the Mac busy. That is
    before init, so a change to what runs from init on, `sv`, the cell
    runtime or a cell, did not do it, and the boot is run again; a
    change to what runs before, the kernel, its configuration or its
    line, or `vzrun`'s devices, may have moved how often it happens,
    which only a count of boots shows. Without that line the guest
    lost its console or hung before it another way, and that is the
    change's to explain.
- **Garden.app by itself** (docs/vzrun.md 9). `host/macos/package.sh`,
  after a `make`, writes `_build/release/Garden.app`: the bundle with a
  kernel, a loader (`_build/loader.cpio`, `sv` alone) and a first disk
  in it, a store whose root starts the compositor, the gateway, the
  source cell, the GPU's cell and the home, `apps.home`, and whose
  source graph holds `src/`. Opened with no arguments, as a double
  click opens it, it boots the disk of its profile in a window:
  `~/.garden`, or the directory `GARDEN_PROFILE` names, which is how to
  try it beside a person's own, `GARDEN_PROFILE=/tmp/g
  _build/release/Garden.app/Contents/MacOS/garden boot`. The first start
  unpacks the disk there. A disk of another version than the app's is
  not booted: a dialog offers to quit or to set it aside and unpack
  the app's. The version is the hash of the root the app's disk holds,
  which `package.sh` writes into the bundle, so it is another whenever
  `sv`, init or a role's binary is, and nothing in the repository is
  raised or kept for it (docs/vzrun.md 9). The `garden` in
  that bundle works on the profile, with one instance, and refuses what needs a repository; its
  `garden mcp` builds a program of the instance's source graph,
  `garden_build apps.<name>.main`, from `main`'s head written into
  `<profile>/src` into `<profile>/_build/apps/<name>.g.bin`, with the
  bundle's `lang` and SDK and the person's LLVM (`brew install llvm
  lld`), and `garden_apps` lists the graph's apps;
  `host/macos/notarize.sh <identity> <profile>` signs the app for other
  Macs and has Apple notarize it.
- **Raspberry Pi 5.** Raspberry Pi OS 64-bit; the default kernel uses 16 KiB
  pages and has KVM. `sv` ran there as a normal process in M0; since M2
  step 4 it refuses to run cells without a store, because every cell gets
  a heap. The Pi gets a device path with its own milestone. Its display
  will want the kernel's DRM, which `sv` drove until rsms/garden#190
  removed that code with the last device it had: docs/m4.md 2 names the
  commit that holds it and what it holds, to read before writing it
  anew.
- **Build:** `make`, anywhere clang, lld and GNU make 4 are installed
  (`gmake` from Homebrew on a Mac whose `make` is the system's 3.81,
  which the `Makefile` refuses, section 5). It produces
  `_build/sv` (`sv/` is the source directory, so the binary cannot be `./sv`)
  and `_build/apps/<name>.bin` and `_build/tests/<name>.bin`; on macOS
  also the initramfs and `Garden.app`.
  One `Makefile`, no cmake or cargo. It rebuilds what is out of date:
  every object lists the headers it read and the `Makefile` itself, so a
  build after no change runs the formatter and nothing else, and
  `make -j` is safe. `make build` is the same without the formatter.
  `make` is for Garden itself, for the people and agents who work on
  it: an app's binary is not a goal of it, and it refuses one, naming
  the script.
- **Build one app:** `tools/build-app.sh <app>`, the app its C source,
  `apps/<name>.c` or `tests/<name>.c`, or its program as `lang` names
  it, `apps.<name>.main` or `tests.<name>.main`, the binary under
  `_build/apps` or `_build/tests` by the same word:
  `tools/build-app.sh tests/hello.c` writes
  `_build/tests/hello.bin`, `tools/build-app.sh tests.hello.main` writes
  `_build/tests/hello.g.bin`, and each prints the binary's path; only
  `make` builds `apps/source.c`, which links lang's library. It runs
  that binary's steps of the whole build and nothing else: for a program
  `_build/lang build src tests.<name>.main`, then the C compiler, the
  link with the runtime's objects and `cell/cell.ld`, and
  `llvm-objcopy`, in a tenth to a third of a second
  (docs/measurements/build-app.md) where the whole build takes tens.
  The binary is byte for byte the one `make` builds, because what it is
  built with, the two compilers, the root of the source tree, the flags,
  the runtime's objects and the link, is read from `_build/app.env`,
  which every `make` writes from the `Makefile`'s own variables: no flag
  is in the script. The steps write to a directory of the run's own and
  the binary is renamed into place, so any number of them run at once,
  for one app too, beside a running instance or a serving `garden
  mcp`. It builds neither `lang` nor the runtime nor `sv`, runs
  no test and no formatter, and keeps nothing between runs but this:
  it removes the executable the whole build linked that binary from, so
  that the next `make` makes the binary again and does not take the
  script's for its own. It fails at once, saying what and to run
  `make`, when the record, `_build/lang` or an object of the runtime is
  missing, and when the `Makefile`, anything under `cell/`, `lib/` or
  `lang/`, a file that left them among it, `src/prelude.g` or the
  language's two documents, whose examples are the compiler's tests,
  changed since the whole build that wrote the record began: a change
  there is a change to Garden, and needs `make`, whose tests gate
  every app and which builds every other binary too. `make
  _build/app.env` is the least that cures a refusal: the compiler, the
  runtime, their tests and the record, and no app, for when another
  app's source keeps the whole build from finishing. A program is
  made from the whole of `src/`, since a file added anywhere between a
  name and the root can change what the name means, so a file under
  `src/` that does not parse fails the build of every binary in the
  language until it is mended; in the whole build a change under `src/`
  runs `lang` for every program, and the C compiler and the linker for
  those whose C changed. The
  binary is what a run reads: `garden load` and the boot of a binary on
  the share both take `_build/tests/<name>.bin` from the Mac, so no
  reboot and no initramfs follow the build of one app; the initramfs
  holds the binaries only for the shipped form without a share. In a
  `Garden.app` by itself the script is its SDK's, beside a record for
  it, `_build/sdk.env`, and builds a program from the source tree and
  into the directory it is given, none of the checks above but the
  tools', with the bundle's `lang` and the person's LLVM
  (docs/vzrun.md 9).
- **Run:** `./run.sh _build/tests/hello.bin` on the Mac, after `make`.
  Several binaries run as several cells: `./run.sh _build/tests/hello.bin
  _build/tests/wait.bin`. The other tests: `tests/fault` (a fault record, the
  run ends), `tests/memory` (a Memory object created, mapped, written and
  read, and one of two blocks mapped on a block boundary), `tests/wait`
  (a cell that only waits: not run while others work, and a reported
  deadlock once nothing else can run), `tests/hog` with `tests/neighbour`
  (a slot's share of memory, which its cells' Memory objects are
  charged to with their RAM, with `incognito=1`: the hog takes objects
  until `sv` refuses, at 220 MiB, an eighth of the machine, the
  neighbour beside it is then given 1 MiB, and the hog drops all it took and takes the same
  again; then a cell spawned by a cell it spawned, neither with a share
  of its own, gets nothing while the hog holds its share, a cell it
  spawns after dropping 8 MiB gets those and the hog none of them, and
  the hog has them again once that cell is ended), `tests/churn` (what a cell gives back is its to have again:
  2,000 objects of 64 KiB and 16 of 4 MiB each found zero when new,
  2,000 of 1 MiB and 2,000 Channels made and dropped and timed, 150
  cells spawned and ended, and 20 that each end with two Channels
  parked in each other's queues, which `sv` discards where the cell
  ends; `sv`'s "objects" line at the end of every
  run says what is left in use, its own), `tests/captable` (a cell's
  capability table grows a step at a time to every index a handle has,
  cell/sys.h `SYS_CAP_SLOTS`, with `incognito=1`: READ clones of a Memory
  capability until `CAP_CLONE` is `SYS_E_FULL`, 65,535 handles in all,
  each dropped, refused when dropped again, and the table filled again,
  both fills timed, the first growing the table 511 steps; a clone and
  its drop timed with a few held and with all but one, and a message
  the cell sends itself with a few and with every slot held, the same,
  since a delivery walks the cell's records of the endpoints it takes
  from and not its table; then cells spawned from it
  each fill a table, charged to its slot's share of RAM, until one is
  refused before its table is full; `sv`'s "capability tables" line at
  the end says the largest table and the steps refused), `tests/channel`
  (the mailbox end to end in one cell, docs/mailbox.md 11: a Channel of
  depth 1 with a SEND-only and a RECV-only end, a send taken at once,
  one into the buffer and one pending with its TAKEN, several events
  from one WAIT, CAP_CLONE and its refusals, a READ clone moved with a
  message, MSG_SEND's and MSG_RECV's refusals, closing by drop both ways
  with CLOSED, the queue drained after the close and a pull after it
  answered with CLOSED, a pending send's TAKEN and CLOSED naming 0 once
  the handle it went through was dropped, a rendezvous, a send and its
  WAIT in one doorbell, which a refused send does not wait in, 128 sends pending and
  the 129th refused, twenty capabilities with RECV on one endpoint, each
  pulled on, and a message arriving once when all but one are dropped,
  the handle a message names moving to another of the cell's when its
  slot is dropped, standing and counted; beside `tests/wait` its knock
  on the boot
  Channel wakes the other cell), `tests/spawn` (SPAWN: two cells of entry
  1 from a clone of a SEND end each, their lines back on the parent's
  RECV end, then an entry 2 that only waits, ended by the drop of its
  Cell handle, which closes the Channel, one whose Cell handle a
  discarded message held, then the Cell handle's `STARTED` and `ENDED`
  with an entry 3's code, on a handle the parent sent to itself and on
  one it took from a message after the cell ended, and one more ended by
  the parent's exit with its handle held), `tests/pause` (CELL_PAUSE,
  cell/sys.h "Pausing a cell", with `incognito=1`: a cell that counts in
  a loop with no exit stays at its count for 100 ms paused and counts on
  resumed, a second pause and resume 1; the cell that a cell paused in
  `WAIT` spawned counts on; the refusals a Cell handle's holder meets,
  the cell itself and an ended cell among them;
  three requests to a cell paused in `WAIT` answered in order once it is
  resumed; a cell paused on a borrowed thread, `sv`'s line `paused while
  running on cell <n>'s thread`, and a paused lender, `paused in WAIT,
  lent to cell <n>`, whose answer waits for its resume; a paused cell,
  running and in `WAIT`, ended by the drop of its handle; then `pause:
  ok`, and a request to a paused cell waited for, which `sv` reports as a
  deadlock with that cell `paused`), `tests/incarnation` (the System's
  holder names a cell by its slot and its incarnation, cell/sys.h
  `CELL_STOP`, with `incognito=1 first=0`, init's stand-in: a counter
  spawned, found in the inspector's records and stopped by its
  incarnation, a second spawned into the slot it left, a STOP, a PAUSE
  and a RESUME naming the first one's incarnation refused while the
  second counts on, a pause and a resume by the second's and by 0,
  which names whichever cell runs there, an incarnation with a Cell
  handle refused, and a STOP by 0 that ends it; each `EXITED` names
  the incarnation that ended; then `incarnation: ok`), `tests/refuse` (a start the host refuses is a result,
  docs/m6.md 5: two spawns, one into a slot never used and one into the
  slot it left, then 63 cells that wait, which fill the first chunk of
  `sv`'s table of cells, and a spawn into slot 64, the first of a chunk
  never made; with `refuse=<n>` before the binary `sv` refuses the n-th
  host call those starts make in place of making it, 1 to 23 for the
  first two, 109 for a madvise of a later slot's RAM and 891 for the
  chunk's mapping: the spawn
  it falls in returns `SYS_E_FULL` with its handle left, is made again
  and succeeds, and `sv`'s "starts the host refused" line names the
  call; the chunk's part is 65 cells at once, and where `sv` has no
  room for them, with `cells=` below 65 or less memory, it says so and
  ends as after the first two), `tests/cells` (as many cells as the
  machine's memory holds,
  docs/m6.md 5: a tree from one binary, a root, branches and a hundred
  leaves a branch, each leaf heard before the next is spawned, until a
  SPAWN is refused; the root says how many live beside it, what the
  refused SPAWN returned and what a leaf's spawn took at the tree's
  10th cell, its 100th and its last, then drops its Cell handles, which
  ends every cell of the tree in one burst, and says how long that
  took. `sv` asks the machine's memory at every start and refuses the
  one it has no room for with `SYS_E_FULL`: its "cells" line at startup
  says about how many more the memory holds then, about 1,765 with 2,048 MiB
  at the megabyte a start asks for, and the limit of slots beside it,
  and its lines at the end the most cells that lived at once and how
  often the memory had no room. `cells=<n>` before the binary caps the
  slots: `cells=20` for a small tree. A tree is charged to its root's
  share of the object table, which holds 122 cells beside the root, so
  more are several trees: the binary three times is 369 cells and eight
  times some 960, with 1.3 GiB of the 2,048 MiB still free and nothing
  refused for the memory, a cell that waits in a slot after the eighth
  being 0.40 to 0.44 MiB of the host's
  (docs/measurements/gc-sections.md). With
  `cells=250 first=3`, the binary three times and
  `_build/apps/init.bin` after them, the burst is more ends
  than init's queues hold, and `sv`'s "exits owed to init" line says
  how many waited and that none was never told), `tests/promise` (memory
  `sv` promised is memory the cells after it do not get, docs/m6.md 5,
  with `incognito=1` and the binary three times: each root makes 64 MiB
  of Memory objects and touches none, spawns cells whose 10 MiB of
  `.bss` is promised at their SPAWN and of which they take 6, and wait,
  until a SPAWN is `SYS_E_FULL`, 14 a tree at the tree's share of
  memory, which holds the 64 MiB too, then writes and reads back every
  page of its 64 MiB beside them),
  `tests/swell` (what `sv` refuses of the RAM cells take, the same
  section, with `incognito=1`: each root makes 32 MiB of Memory objects
  and touches none, spawns cells whose `.bss` is promised at their
  SPAWN until one is refused, then grows data stack 0 by 48 MiB, saying
  each megabyte, until a block is refused, its stack's line and fault
  record ending it and its cells; the binary four times, 17 cells a
  tree and 10 MiB of each root's stack, every refusal is for a slot's
  share, which `sv`'s line says holds 32 MiB of Memory objects, and
  `sv`'s "RAM refused" line at the end says which; eight times, their 256 MiB of objects leave the room less
  than the eight shares, and later refusals are the machine's room's,
  `sv`'s "memory" lines; never the kernel's panic), `tests/readonly` (a write
  through a READ-only clone: a permission fault, the run ends),
  `tests/ping` with `tests/pong` (a READ clone and 64 KiB cross between two
  cells, then 1,000 message round trips timed three times: standing,
  with the send and the WAIT in one doorbell, which `sv` hands off, and
  counted by a MSG_RECV before each WAIT; `sv`'s "hand-offs" line says
  1002 taken, or one fewer when pong was not yet waiting at one of the
  two pairs before the passes), `tests/handoff` (the hand-off,
  docs/m3.md 2, with `incognito=1`: a cell that sends and waits in one
  doorbell lends its thread to the cell it woke; an exit and a round
  trip in two doorbells a side and in one, three passes, a doorbell that
  wakes two cells and hands nothing off, then a lender and a cell it
  lends to, seven times: a third cell's message and the
  lender's COMMITTED reach the lender while the borrowed cell computes
  for 100 ms between a slot's push and its doorbell, the borrowed cell
  waits without answering, it faults, the lender is stopped, the
  borrowed cell is stopped, and it stops itself in the doorbell whose
  WAIT parks it; `sv`'s "hand-offs" line at the end says 3007 taken, 2
  recalled for an event, 1 ended by the lender's stop and 2 by the
  borrowed cell's; with `compositor=0` before it, as the Display's holder,
  which neither lends nor borrows: 200 refused, and 1 taken between two
  of its cells that ends when the borrowed one is given the Display),
  `tests/idregs` (the ID registers a
  cell sees, checked against the ISA baseline in `cell/sys.h`),
  `tests/space` (a record across three heap blocks, kept from boot to
  boot; the space ops through the raw ring and their refusals; a space
  mapped in the high half, written, committed, closed and read back by
  id; every boot adds two spaces to the store, which the next boot's
  store line shows), `tests/owner` (a space's owner and its birth,
  docs/store_plan.md 13: on the first boot of a store a space made under
  the default store and dropped before a commit named it, found by no id
  at once, and one dropped behind 40 new spaces held, the same; one
  opened through the store by its id and refused through the heap, one
  committed with the heap's record of the ids, one under a new space,
  refused a commit without its owner and born with it, one born by a
  commit of it alone, whose generation is the flush's to come and a
  COMMITTED reaches, and one whose new owner was let go of, shed by the
  walk and refused a commit; on the boot after it the records the first
  left on the dying list walked away at the open, which `sv`'s line
  says, and on every later boot the committed one opened through the
  store, its byte read back, the other two found by no id, and the one
  under a space opened through its owner and refused through the store;
  and beside a copy of itself
  under another name, `cp _build/tests/owner.bin _build/owner2.bin` then
  `./run.sh incognito=1 _build/tests/owner.bin _build/owner2.bin`, each
  given the other's id and a READ clone: the id refused through its
  store, its heap, a space of its own and alone, the clone reading and
  refused a commit), `tests/counter` (the heap's record counts the boots:
  1, then 2; two of them in one boot share the heap and count on; with
  `fork=1` before the binaries the second runs on a copy-on-write fork and
  both print the same; every boot with `fork=`, this test's or another's,
  forks a heap and a store for good, a space and its forks are at most
  16 and nothing deletes a fork yet, so the sixteenth boot with `fork=`
  of one binary on one store image ends `sv` with a message, and
  `incognito=1` forks on a clone the run throws away),
  `tests/uncommitted` (one increment committed, a
  second not: the next boot is one ahead, not two, and so is the next
  cell of it in one boot, also beside a replicator, whose watch of the
  store keeps nothing of what a cell left uncommitted: `garden load
  _build/tests/uncommitted.bin` twice into an instance booted with
  `offscreen=1 incognito=1 gateway=0 replicator=1
  _build/apps/gateway.bin _build/apps/replicator.bin` says `committed
  1, then 2` and `committed 2, then 3`), `tests/header` (29
  heap headers, each written into its own heap and a child spawned onto
  it: the nine that are a heap's, whole or part-written, are completed
  and the child runs; the twenty that are not end the child with a
  fault record each and are left as written; nothing committed; alone
  and without `fork=`),
  `tests/share` (two
  of it at once on one new heap, or up to eight, with `incognito=1` since
  its commits are real: the cells look for the root together, one records
  it and the others get it back; each allocates 3,000 tagged pieces while
  the others do and commit, and finds every tag intact, the root the
  one it was given and recorded by no two cells), `tests/race` (20
  commits of 32 blocks with `SYNC` while a cell it spawns, which holds
  the binary's heap and opens the space through it, fills them on another
  core; the next boot verifies every revision, and the one after races
  again, docs/m3.md 6), `tests/stack` (two data stacks:
  1 MiB written on one and a page on the other and read back, the first
  trimmed to a page and grown again, then the page-in numbers of
  docs/stacks.md 7), `tests/membench` (the runtime's `memset`,
  `memcpy` and `memmove`, cell/mem.c: every length 0 to 300 at every
  alignment 0 to 15 with guard bytes either side, `memmove`'s source at
  every distance up to 80 bytes either way in one buffer, then `memset`
  and `memcpy` of 64 bytes, 4 KiB, 1 MiB and 4.6 MiB timed at aligned
  and unaligned addresses, docs/measurements/memset-memcpy.md), `tests/boundary` (a single register's store across
  the boundary of two space windows with both closed, only the first and
  only the second, the two blocks mapped as neighbours and then apart in
  IPA, and the runtime's `memcpy` across it right after a commit, every
  byte read back as stored, docs/m3.md 4; with `incognito=1`, since each
  run leaves three spaces in the store), `tests/guard` (the first byte of
  data stack 0 and its last, 2 GiB up, written and read back, then a
  write into the guard above it: a fault record, the run ends), `tests/ramtouch` (a cell's
  RAM past the blocks the binary's word names committed at its first
  touch, and only the unit after the last one committed, cell/sys.h
  `SYS_CELL_RAM_SIZE`: the three blocks after the start's stored into in
  order, one after a load, and read back, and four more first
  touched by a `stp` with a pre-index, an `ldp`, a load into its own
  base and a store across a block's end; a WRITE from a block
  never touched and into one, each `SYS_E_BOUNDS`, and from a touched
  one written; then a child that stores into the guard below its native
  stack, which `sv` refuses and hands back as an external abort, and one
  that jumps into RAM it never touched, which the host does the same
  for; two that grow a data stack until `sv` refuses a block of the
  pool past the slot's share, one in the page-in's zeroing of a table
  and one at the program's store, each `cell: stack 0: sv has no RAM
  for byte <n>` before its record; and one that stores 64 MiB past the
  last block its RAM has, `a stray access`: five fault records, the run
  goes on, `ramtouch: ok`; with `incognito=1`), `tests/grown` (a cell's
  RAM past its first GiB, with `incognito=1 mem=49152`, a machine whose
  eighth holds it: a cell spawned twice into one slot, each filling
  three data stacks to 5 GiB, stack 0 to its whole 2 GiB, the pool
  walking over the boot state's block and past 2 and 4 GiB, where the
  unit `sv` commits becomes 4 and 8 MiB, every page read back, then 2 GiB
  trimmed and 1 GiB filled again from the pages given back; the second
  runs because the first one's end gave its RAM back; `sv`'s last line
  says 1,663 units at first touches in 3 extents; on the usual 2,048 MiB
  it is refused at its share and exits 1), `tests/large` (a large
  Memory object, with `incognito=1`: the largest of a power of two that
  the share holds, 128 MiB on the usual machine, made, mapped, found
  zero, a word stored in every page and read back, by three cells in
  turn, each in the slot the last one left: one drops it, one sends it
  to the first cell, which maps and reads it, and one has a send of it
  refused, finds it mapped where it was and exits with it mapped; the
  first cell times its own turns beside each, a NOP and what it takes
  from its queue, counts the round trips it made while each mapping
  ended, about a hundred, runs a cell once more at fewer than 16 and
  fails at fewer than 16 twice, a doorbell that waited for the end, or
  at a turn of 500 ms; its longest turn beside each cell, 4 to 6 ms, is
  the Mac's stop at a mapping's end, which it shows and does not check;
  it commits the heap they share at the moment a mapping ends, so that
  `sv`'s "pool" line says 2 or 3 windows were settled after a cell's VM
  was busy; for objects of 16 GiB, `./run.sh incognito=1
  agent=1 gateway=0 mem=40000 _build/apps/gateway.bin` and `garden load
  -w 200 _build/tests/large.bin ram=20000`: a drop is the dropping
  cell's 1.5 to 1.8 s and nobody else's, but for what the Mac's nested
  virtualization takes of every cell, about 25 ms a GiB,
  docs/measurements/memory-large.md), `tests/kv` (the key-value
  store of docs/kv.md in a cell: its first boot fills 1,000 entries,
  pins a reader across a write, aborts, rolls back to a savepoint, forks
  and lands, opens the same space READ-only, earns every refusal,
  compacts and commits store and heap with `SYNC`; the next boot reads
  everything back and commits one more entry as three blocks),
  `tests/notes` (a note, its index entry and a photo space per boot in
  the cell's default store, committed with the heap in one transaction;
  `tools/corrupt.sh super newer` between boots breaks the newer
  superblock's front copy, its copy at the end serves and nothing is
  lost, and `super newer both` has the next boot run from the older
  superblock, without the last note and its photo together; with
  `fork=0` the boot posts into forks of heap and store and the next
  boot finds the count as it was),
  `tests/kvbench` (the store's numbers of docs/kv.md 8, acceptance 5;
  each run adds about 150 blocks to the store image), `tests/kvt` (the
  default store's root as a tree, docs/kvt.md: 1,000 entries in two
  orders into two roots give one hash, edits on both sides, the diff
  listed, a merge both ways gives one hash again, the host's time printed
  as a date; the next boot finds the merged entries), `tests/kvtbench` (the
  tree's numbers of docs/kvt.md 7, acceptance 4; each run adds two stores
  to the image), `tests/kvsync` (two trees synced over a Channel,
  docs/kvts.md 5: two of them with `fork=1`, the second on forks of heap
  and store, say HELLO with their replica ids, the lower serves the
  higher's pull and then pulls back, and both print one root hash over
  6 entries, more on every boot, fifteen boots on one store image
  without `incognito=1` (`fork=` under `tests/counter`); with `peer=<cell>` the cell's boot
  capability is instead the Channel to another Garden through the peer
  port, and `garden link` joins two instances booted with it),
  `tests/kvsyncbench` (the sync's numbers of docs/kvts.md 7, acceptance
  4: a snapshot of 10,000 entries, then pulls 10 and 1,000 apart, in
  frames, bytes, round trips and time, over the boot Channel with
  `fork=1` or through `garden link`; nothing committed), `tests/revflood`
  (a cell cannot fill `sv`'s table of pending REVISIONs, docs/kvr.md 2:
  five rounds of a hundred snapshot handles to its own space, a commit
  and the handles closed, the queue never drained between; sv lives and
  the queue's events are counted at the end), `tests/revision`
  with `tests/revreader` (the reader in another cell, docs/kvr.md 2: the
  writer commits ten rounds of a store of its own, made under its
  default store, with its live store a round ahead, closing the store
  between rounds and opening it again through the default store, and
  sends the reader a READ clone of it, so that the reader's snapshots take every
  path of the pool (docs/snapshots.md 6), the reader reads each
  committed round through a snapshot mapping and hears a REVISION per
  commit, then prints the REVISION's cost and a snapshot's under the
  writer's handle, shared and from the drive, and ends the run with a
  store through the snapshot window), `apps/replicator` (the replicator, docs/kvr.md 3 and 5, named
  by `replicator=<cell>`, which implies the peer port: it keeps every
  tree store of the Garden in step with the other Garden's, finding a
  tree and its root in the meta page its watch maps (docs/snapshots.md
  4), straight
  into a store no cell holds, or through the holder's runtime while it
  runs), `tests/journal` (a program whose store the replicator syncs: an
  entry per boot, every entry printed; it exits without a replicator and
  stays with one, printing again at every notice that its store was
  filled), `tests/kvrbench` (the replicator's numbers of docs/kvr.md 8,
  acceptance 6: 1,000 entries on an odd boot, 10 on an even one, exiting
  on the first two boots and staying after, the pulls timed by the
  replicator and a commit's time printed against the other side's
  notice), `tests/pages` (page revisions, docs/revisions.md 6: its
  default store used raw and grown to 32 blocks, one byte committed as
  one page, a byte in every block as 32, the same page committed a
  thousand times and timed, ten pages one per commit with the fold
  once the block lies in eight runs, a snapshot reading it all back;
  every later boot checks the value before and commits one more, after
  `tools/corrupt.sh node` broke a copy of block 0's node too, the other
  serving, and ends at its first access to block 0, the store naming
  the page, after `tools/corrupt.sh page` broke page 7's; with
  `fork=0` leaving the originals as they were),
  `tests/objbench` (the object store's numbers, docs/store_plan.md
  step 2: a commit of one page into an object of one page, of a full
  block and of 1 GiB, 200 times each and timed, the bytes in `sv`'s
  commit lines; then objects of one page created and committed 64 to a
  commit until the store's records are full, 16,377 beside the heap and
  the store; the next boot opens each by id in a scattered order and
  times its first read, and `sv`'s open line says what opening the
  store with them took; with `incognito=1`, or on an image of its own
  for the second boot),
  `tests/pressure` (the pool under shadows, docs/revisions.md 3 and
  docs/snapshots.md 2: 122 blocks of a space loaded, then a byte stored
  in each of 204 others, fewer than a slot may hold uncommitted, whose
  shadows fill the rest of the huge units, the last stores' none, then a
  snapshot of the last block stored into, read from the drive into a
  unit that becomes its shadow, one of block 0 onto its small shadow,
  and a fresh space whose block 1 is loaded at its first store by
  taking a shadow's unit before any clean block is evicted, a commit
  whose line says how many blocks were hashed without one, and four
  blocks read back from the drive),
  `tests/evict` (the pool a cache of what cells touch, docs/project.md
  10, with `incognito=1`: a space of 640 blocks, a quarter more than the
  pool's huge units of 2,048 MiB, 512 (a larger VM's pool, half of
  what it holds, keeps all 640), written and committed in batches, what a first
  access costs by kind of block, then the whole space in one map that
  loads nothing, read and verified start to end, 640 first accesses
  that evict the clean block loaded longest ago once the pool is full,
  and back, 128 of them; a second cell spawned beside the 640 mapped
  blocks writes, commits and reads back 16 of its own, and two seconds
  of NOP round trips beside a cell that reads the space in a loop say
  what a doorbell waits while another cell's loads hold `sv`'s lock;
  `sv`'s pool line at the end counts the first accesses, the blocks loaded
  and the units evicted; two of it with `mem=4096`, 1,280 blocks over a
  pool of 896 huge units, evict there too), `tests/dirty` (a program that stores and never
  commits, with `incognito=1` beside `tests/hello`: a byte stored in
  each of 600 blocks, none committed, until its slot holds half the
  least pool's huge units dirty, `SYS_DIRTY_SHARE`; `sv` ends the cell at the
  next store with a line that names the share and what the slot holds,
  the writes go with the space, and `tests/hello` runs on; five of it
  with `mem=8192`, a pool of 1,920 huge units, each ends at its own
  share, whatever the others hold dirty),
  `tests/spacedirt` (one space written past what one `COMMIT` writes,
  with `incognito=1 mem=8192` and the binary four times, four slots on
  the binary's default store: three store into 256 blocks each, the
  fourth into 256 more and `sv` ends it at its 256th with a line that
  says the space would hold more than one `COMMIT` writes, 1,024; then a
  `COMMIT` of the store and a space of its own, 1,025 blocks, is
  `SYS_E_FULL`, and each alone commits, the store's 1,024 blocks of
  four slots' writes in one; on 2,048 MiB the pool ends the cells
  first),
  `tests/hoard` with `tests/tidy` (one program's uncommitted writes do
  not end another cell, docs/m6.md decision 5, with `incognito=1`: a
  cell the hoard spawns stores into 256 blocks, the whole share, and
  exits without a commit, and the hoard then stores into 256 of its own,
  which it can only because the spawned cell's went with it; tidy writes,
  commits in batches and reads back a space of 512 blocks while the
  hoard holds its share; the hoard's next store, past the share, ends
  it with `sv`'s line, its writes are discarded, and a cell tidy spawns
  then does tidy's round again; tidy exits 0, and `sv`'s pool line says
  514 dirty units were discarded and at most 256 huge ones held by one
  slot),
  `tests/time` (the wall clock and the time zone, docs/time.md 7: the
  clock once a second for twelve seconds as a date in UTC and as the
  time of day in the Mac's zone, with its offset and name, and a line
  when the wall clock stepped against the monotonic clock; with
  `pause=5` before the binary `vzrun` pauses the VM three seconds in for
  five, which stops the guest's clocks as the Mac's sleep does: `sv`
  says `stepped +5249.989 ms` and the lines go on at the Mac's time;
  `TZ=Asia/Kolkata ./run.sh ...` shows another zone),
  `tests/stall` (what a doorbell waits for while another cell's
  transactions are made durable, docs/m3.md 3, with `incognito=1`: two
  seconds of NOP round trips beside a cell it spawns that commits one
  page with `SYNC` in a loop, beside one that commits without and waits
  for each `COMMITTED`, and alone; each line has the round trips, their
  mean, the longest and how many took 1 ms and 5 ms or more).
  `name=value` words
  on `run.sh`'s line are `sv`'s options and go before the binaries, except
  `incognito=1`, which is `vzrun`'s: the store on a copy-on-write clone
  of `_build/store.img` that the run throws away, so that a test leaves
  the image as it found it (docs/vzrun.md 2), `mem=<MiB>`, `run.sh`'s:
  the VM's memory, 2048 without it, for a test that wants a larger
  machine (`tests/grown`), `pause=<seconds>`, the
  test of `tests/time` above, and `display=1` (or
  `display=<W>x<H>`, the size in points), also `vzrun`'s: a window on
  the Mac that shows what the stream of the GPU ring that has the
  window's WebGPU surface draws on it, at the screen's ticks, 120 Hz
  on a ProMotion screen, and is black while no stream has it
  (docs/vzrun.md 2, docs/m7.md 6). It needs `gpu=<cell>` on the line,
  for which `run.sh` adds `vzrun`'s `gpu=1`: without that `vzrun`
  refuses, `vzrun: display= needs gpu=1: a window shows what is drawn
  on its WebGPU surface`. The guest has no display device. `sv`'s
  Display is in memory, 1280 by 800 at 60 Hz, with a window and
  without one, and `sv` says so at every boot, `sv: display: memory,
  1280x800 at 60 Hz` (docs/m4.md 2). The window can be made
  fullscreen, by its
  green button or Control-Command-F, and `fullscreen=1` beside
  `display=1`, `vzrun`'s as well, has it fullscreen before the VM
  starts, the surface the screen's size; `background=1` beside it
  shows the window behind the
  application that has the keyboard (docs/vzrun.md 2). With the window
  come the Mac's
  keyboard and pointer, as records on a port of a virtio console
  device that `vzrun`'s own view writes (docs/vzrun.md 1): `vzrun` puts
  `window=1` on the kernel's line when it shows a window, `sv` looks
  for the port with that word and gives it to the compositor as the
  Input with the Display, the pointer scaled to the Display's mode
  (docs/m5.md 2 and 3).
  `input=<file>` before the binaries replays a text file on the share,
  one event per line with its time in milliseconds from `sv`'s start
  (`300 move 100 80`, `900 down left`, `1200 wheel 0 -120`, `1500 key 30
  down`), through the same path as the devices: `./run.sh compositor=0
  input=tests/framebuffer.input _build/tests/framebuffer.bin` prints the
  ten records of tests/framebuffer.input. The compositor routes input
  (docs/m5.md 4): `tests/clicker` beside it with `input=tests/clicker.input`
  prints every pointer and key message and turns its rects on and off,
  `tests/typer` with `input=tests/typer.input` types "Hello Garden" into
  its field; with `display=1` instead the hand does it, four seconds
  each. Two clickers beside the compositor show that only the tile
  under the pointer hears. With a home only it has a tile, and another
  client is on screen and hears the pointer only where a CELL node of
  the home's shows it (docs/m4.md 1, docs/m5.md 4): `./run.sh
  compositor=0 gpu=5 home=1 input=tests/embed.input frames=400
  _build/apps/compositor.g.bin _build/tests/embed.g.bin
  _build/tests/clicker.bin _build/tests/clicker.g.bin
  _build/tests/nothome.g.bin _build/apps/gpu.bin` has `tests.embed`, the
  home, show each clicker in turn in a box of its window, the second
  dimmed, give each the keys without a click and take them back, while
  the clickers hear a key and a press through the box and the home
  hears a key, and `tests.nothome`, a client that is no home, has its
  CELL node and its keys' message refused. `tests/list` with `input=tests/list.input`
  scrolls a hundred lines by the wheel in the compositor, clamped at
  both ends, the cell only printing where it stopped (docs/m5.md 8
  step 4); `tests/slide`'s list scrolls by the wheel too. `tests/inputbench`
  with `input=tests/inputbench.input`, alone or with two `tests/hello`
  beside it, prints a record's delay to the cell's message and a
  click's to its frame over 12 and 1,000 rects, and the compositor's
  last line its hit tests and its input-to-screen times (docs/m5.md 7,
  acceptance 6). The role words `compositor=<cell>`, `gateway=<cell>`,
  `peer=<cell>`, `replicator=<cell>`, `gpu=<cell>`, `source=<cell>` and `home=<cell>` are init's (docs/source.md 8):
  `run.sh` and `garden boot` add `_build/apps/init.bin` as the last binary
  and `first=<its index>` to a line that has one, `sv` gives init every
  root capability and the other binaries, and init starts each binary in
  the slot of its place on the line and wires its role; `sv` refuses a
  role word without `first=`, and `first=` with `fork=`, `snapshot=` or
  `discard=`. `discard=<cell>` before the binaries makes that cell's start
  a development start (docs/lang.md 3, "A type that changed"): a
  persistent root whose stored value is of another form it cannot read
  is its zero value, or a new empty object, with a warning in the log,
  where damage still ends the cell; `garden load` and
  `garden start` take the word `discard` after their others for the same.
  `agent=1 gateway=<cell>` opens the agent port and has init make that cell
  the gateway (docs/m6.md 2, 3), which asks init to load, stop and halt
  over a Channel (cell/init.h): `_build/garden boot gateway=0
  _build/apps/gateway.bin` boots an instance through `vzrun` and waits
  for its pong, in a window in the front, launched through `open` as the
  person would launch it (macOS lets nothing else take the front;
  docs/vzrun.md 2); `background=1` before the binaries shows the window
  without taking the keyboard, `offscreen=1` runs without one, on the
  memory display as `run.sh` does, and `incognito=1` runs on a clone of
  the store image that the run throws away, so that instances can run
  side by side and a test leaves the store as it found it, and
  `pause=<seconds>` and `wgpu=null` go to `vzrun` as `run.sh` sends
  them; and `garden
  ping`, `input` (events in the script's
  words, or `-f <file>` at the file's times), `push <binary>` (the binary
  into init's binary cache, kept in init's store from boot to boot and
  named by the SHA-256 of its bytes, which it prints; docs/source.md 9,
  docs/store.md), `start <hash> <label> [client] [discard] [ram=<MiB>]` (a cell from the
  cache under the label, without a reboot, pinning nothing; `ram=` names
  the share of memory of the cell's slot, for it and the cells spawned
  under it, their RAM, the Memory objects they make and their capability
  tables together, where the default is an eighth of the machine, past
  which a Memory object is refused as a stack is, cell/sys.h
  `struct sys_cell_start`;
  `stop <cell>` ends it, a fault ends only its cell, `pause <cell>` has
  it run no instruction, keeping all it holds, and `resume <cell>` goes
  on, init refusing a role of the root and itself), `binaries` (the
  cache and its pins), `pin <name> <hash>`, `unpin <name>`, `collect`
  (every binary no pin, no running cell and no root of the boot space
  keeps, deleted), `load
  <binary> [client] [discard] [ram=<MiB>]` (a push and a start under `/garden/<path>`, the name
  a boot gives the binary; `tests/runaway`, a program whose data stack
  grows for ever, loaded so into an instance booted with `offscreen=1
  incognito=1 gateway=0 _build/apps/gateway.bin`, ends 223 MiB
  into its stack, `past its slot's share of 220 MiB`, and with `ram=512`
  514 MiB in, `of 512 MiB`, each with the stack's line and its
  fault record, which `garden console` shows; such an instance has
  2,048 MiB, so a share past the machine's room ends at `the machine
  has no room for a unit more`, and a larger cell wants `./run.sh
  incognito=1 agent=1 gateway=0 mem=<MiB> _build/apps/gateway.bin`
  under the same `garden load`), `cells`, `caps <cell>`, `spaces` and `tree`
  (the inspector: sv's tables and the compositor's scene as records,
  docs/m6.md 6; a space with its owner and whether it is new or being
  deleted, docs/store_plan.md 13), `shot [x y w h]` (the display, or a rectangle of it,
  as a PNG of the display's own values, no colour profile and no
  conversion, under `_build/shots/` or at `-f <file>`) and `pixels x y w h` (a small
  rectangle as text, a character a pixel with a legend of the
  colours), `src <operation> [words]` (the instance's source graph,
  below), `test`, `console` and `halt` speak to it, and
  `instances` lists the instances. The boot space's: `garden stage
  sv=<x> init=<x> [compositor=<x>] gateway=<x> [replicator=<x>]
  [source=<x>] [gpu=<x>] [home=<x>]` (each a
  hash or a binary pushed first; a root into the trial slot, its hash
  printed; a root with a compositor names a `gpu` cell, and one
  without is refused, as is a home, `_build/apps/home.g.bin`, without a
  compositor, whose client it is), `roots` (the three slots and which one booted), `try <root>`
  (a second instance, `<name>-try`, incognito on a clone of this one's
  store with `system=<root>`), `activate <root>` (the root made current,
  the instance restarted into it, then declared good, or the failure
  said when it came up from good) and `good`; `garden boot` with no
  binary boots current, or `system=<root>`. A root's init runs under the
  name a test run's has, `/garden/_build/apps/init.bin`, so that the
  binary cache is the one a test run filled, and starts the roles from
  the cache under the labels `compositor`, `gateway`, `replicator`,
  `source` and `gpu`, in slots 0 to 4, and the root's home, when its
  line names one, under `home` in slot 5, as the compositor's client,
  whose boot endpoint is init's and brings it its Channel to the
  compositor and one to the gateway, which serves it what it serves the
  agent port but for what moves bytes to the Mac, input and the boot
  space (docs/m6.md 3; `src/gateway.g`; `tests.reach` as the home prints
  the cells and a namespace of the graph, and as a client says that it
  has no such Channel); with `gpu=`, `sv` makes the GPU
  ring for the root and opens the GPU port, and the compositor,
  `_build/apps/compositor.g.bin`, draws with the GPU (docs/m7.md 4).
  `garden mcp` serves the same to an
  agent as the Model Context Protocol over stdio (docs/m6.md 7):
  `claude mcp add garden -- <repo>/_build/garden mcp`, then the tools
  `garden_boot` (the binaries, none for the boot space, `system`, `sv`'s
  options, `gpu`, the GPU's cell, and `home` among them, and `offscreen`,
  `background` and `incognito` as parameters of their own; the desktop
  is the binaries `_build/apps/compositor.g.bin`,
  `_build/apps/gateway.bin` and `_build/apps/gpu.bin` with `compositor`
  0, `gateway` 1 and `gpu` 2), `garden_stage`, `garden_roots`,
  `garden_try`,
  `garden_activate`, `garden_good`, `garden_src` (`garden src`, the
  operation, its words and a put's or a replace's text as parameters),
  `garden_threads`, `garden_thread_read`, `garden_thread_say`,
  `garden_thread_set`, `garden_thread_agent` and
  `garden_thread_activity` (`garden thread`, below), `garden_apps`
  (every app's source, its header's first sentence and its binary),
  `garden_build` (`tools/build-app.sh` above, `app` the C source or the
  program, `apps.<name>.main` or `tests.<name>.main`, the binary's name and size as the result,
  and the script's or the compiler's lines with `isError` when it failed,
  so that an agent builds the app it wrote and loads it without the
  whole build; with `where`, a ref or a session of the instance's
  source graph, the program at its tree there, through the SDK's form
  of the script, under `_build/at/<where>`), `garden_run` (a program
  built at `where`, `main` by default, pushed and started under
  `<program>@<where>`, its cell's index the result; `garden build <app>
  [<where>]` and `garden run <program> [<where>] [client]` the same from
  a shell; `garden mcp graph` refuses a build without `where` and every
  tool and argument that names a file or a directory of the Mac,
  `garden_src`'s import and export, `garden_input`'s file,
  `garden_screenshot`'s save, push, load, stage and boot, and serves
  the one instance its `-n` names, refusing a call that names another),
  `garden_load`, `garden_push`, `garden_start`, `garden_binaries`,
  `garden_pin`, `garden_unpin`, `garden_collect`, `garden_input`,
  `garden_tree` (what is on screen as records, the first to read),
  `garden_screenshot` (the picture, for how it looks), `garden_pixels`
  (a small rectangle as text, for exact pixels that neither gives) and the
  rest, each but `garden_instances` with an
  `instance`; `vzrun` takes any number of connections to an instance's
  socket at once and puts their requests to the gateway in turns, so
  servers, subcommands and the agent service run side by side
  (docs/m6.md 2), and when the agent ends, the server and the instances
  it booted end with it, while one booted by hand stays.
  `gpu=<cell>` has init give that cell the GPU (docs/m7.md 3; cell/gpu.h):
  the GPU ring, a Memory object of three 2 MiB pieces that `vzrun` maps
  from the Mac, and the Channel to the GPU port, on which a message of one
  byte wakes `vzrun` and `vzrun`'s knock arrives as one; the word is also
  `vzrun`'s `gpu=1`, which `run.sh` adds and `garden boot` always
  does, for a root that names a GPU cell. `./run.sh gpu=0
  _build/tests/gpuring.bin` is the ring's test: the cell maps the ring,
  waits for `vzrun`'s hello and sends a frame for a stream it never
  opened, which `vzrun` answers with `GPU_GONE`; it prints that round trip with both
  sides awake, with `vzrun` asleep and with both asleep, sends more
  frames than the queue toward it holds answers and takes none until
  that queue has been full for a while, so that `vzrun` waits for room,
  and ends on an index that is not one, put while that queue is full:
  `vzrun` closes the ring with no room to say so in a frame, and the
  cell, its answers taken, reads in the ring's header that it is closed. `sv`
  refuses `gpu=` without the port, and ends with a message when the ring's
  memory is not on huge pages (the kernel's line needs `thp_anon=2M:always`).
  `vzrun` links Dawn (docs/m7.md 2) and serves the ring from it, a wire
  server per stream. `apps/gpu` is the cell that holds the ring for
  others (docs/m7.md 4): without a compositor every other binary of a
  `gpu=` line is its client, with a Channel to it as its boot
  capability, and it relays each client's frames to `vzrun` under a
  stream number and `vzrun`'s back; with a compositor on the line the
  compositor is its one client, sent its end of the Channel by init
  (below). `./run.sh gpu=0 _build/apps/gpu.bin
  _build/tests/gpuclient.bin _build/tests/gpuclient.bin
  _build/tests/gpuclient.bin` is its test: each client asks Dawn for an
  adapter and is given one; the first then sends bytes that are no
  command and the third a frame of no kind, which ends the stream of
  each, by `vzrun` and by the GPU's cell; the second goes on, times 200
  more adapters, asks for 6,000 before it takes an answer, more than
  the queue toward it holds, then for 60,000 as fast as it can write
  them, more than its own queue holds, and gets every one in order.
  `src/wgpu.g` and `src/wgpu/` are `wgpu`, WebGPU in the language for a
  client of the `gpu` cell, its names WebGPU's in lower case and an
  interface's methods under its name, `wgpu.device.createbuffer`
  (docs/m7.md 5). `./run.sh gpu=0 _build/apps/gpu.bin
  _build/tests/wgputest.g.bin` is its test: an adapter and a device over
  the wire, a WGSL compute shader made in the cell, a million numbers
  written, squared and read back through a mapping of 4 MiB, every one
  checked; and a triangle drawn through a render pipeline into a
  texture of 64 by 64, copied to a buffer and read back, every pixel
  checked and the SHA-256 of them printed, the same on every run on one
  machine; two quads, an instance each, in the colors of a texture
  written in the cell, the second blended over the first, read back and
  every pixel checked; a shader that does not compile, whose error the program
  reads on the device's events, a channel of the connection; and the
  device destroyed, whose loss comes there too. With `wgpu=null` before
  the binaries, a word of `vzrun`'s that `run.sh` and `garden boot` pass
  on and `sv` never sees, and one for a run without a window, every
  stream's adapter is Dawn's Null backend's whatever it asks for, and
  the same test calls every function of the library once:
  the Null backend runs nothing and keeps no contents, so the run shows
  that the server took every command and every answer came back, which
  keeps the library's hand-written commands equal to what Dawn's server
  takes (docs/m7.md 6). `tests.wgpubench` beside the `gpu` cell prints an empty
  submit's round trip to its work done and a 16 MiB write and read
  (docs/measurements/m7-a2-wgpu.md). The `gpu` cell's line at a stream's
  end says how long `vzrun`'s next frame for the stream came after a
  frame of the client's went onto the ring, on average over the stream.
  With `display=1`
  beside `gpu=<cell>` there is a window, whose WebGPU surface (docs/m7.md 6)
  the first stream that asks is given: `./run.sh display=1 gpu=0
  _build/apps/gpu.bin _build/tests/gpugradient.g.bin` has
  `tests.gpugradient` draw a moving gradient on it through `wgpu`'s
  surface calls for 1,200 frames after half a second it does not
  count, 60 frames at 120 Hz, one at every tick of the screen that says a
  drawable is there (`wgpu.runsurface`, `wgpu.tick`,
  `wgpu.surface.configure`, `getcurrenttexture` and `present`), and
  print the frames a second, the ticks that went by without a frame
  and those that said no drawable, an error of the device's failing
  it, and `vzrun` how many of the frames were drawn on a drawable
  and how many found none, and how long they took from Dawn's present
  to the glass; without `display=` it says that there is no surface.
  The surface is the window's size in the screen's pixels: resize the
  window or make it fullscreen, and the cell says the size it is told,
  with the screen's pixels to a point, and draws at it.
  Minimize the window or cover it whole, and the cell says that the
  display sleeps and draws nothing until it says that it is awake.
  `peer=<cell>`
  has init give that cell, as its boot capability, the Channel to the peer port,
  a second console port that `vzrun` bridges to a socket (docs/kvts.md
  5); `garden boot -n a gateway=0 peer=1 _build/apps/gateway.bin
  _build/tests/kvsync.bin`, the same as `b`, then `garden link a b` copies
  bytes between the two instances' peer sockets until a cell of each has
  exited, and both print one root hash; an instance named `-n` runs on a
  store image of its own, `_build/<name>.store.img`, made when missing.
  `replicator=<cell>` has init make that cell the replicator (docs/kvr.md 3):
  `garden boot -n a gateway=0 replicator=1 _build/apps/gateway.bin
  _build/apps/replicator.bin _build/tests/journal.bin`, the same as `b`,
  then `garden link -w 4 a b`: each journal's entry reaches the other's
  store, while the journals run or after they exit; `garden link` with
  `-w` lasts that long and leaves the agent sockets alone, so that a
  `garden load` runs beside it, and without `-w` holds them to end when
  a cell of each side has exited.
  `source=<cell>` has init make that cell the source cell (docs/source.md
  6), which holds the instance's source graph in its default store,
  under the label `source` in every run, and which only the gateway
  speaks to: `source=` without `gateway=` is refused.
  `_build/garden boot gateway=0 source=1 _build/apps/gateway.bin
  _build/apps/source.bin` boots an instance with one, `_build/garden
  src import src` puts `src/` into its graph, and `garden src
  <operation> [words]` is `lang graph`'s operations and words (below)
  on it, a text on the standard input, the status the exit status;
  `garden src export [<where>] <directory>` writes a tree out. With a
  replicator beside the source cell on each of two instances `garden
  link`ed, the refs of both meet: a commit on each ends on one head
  (docs/source.md 5). The graph is canonical and
  `src/` its export, which `make` builds from and a pull request shows:
  a change made in `src/` reaches an instance's graph by `garden src
  import src`, and one made in the graph reaches `src/` by `garden src
  export src`, then git. `src/.base`, which git ignores, names the
  commit the directory is, so an import after the graph moved on is a
  merge. `home=<cell>` has init start that cell as the home, as a root's
  `home=` does (below): the compositor's client, whose boot endpoint is
  init's and brings it its Channel to the compositor and, with
  `gateway=`, one to the gateway (`src/gateway.g`, `gateway.open`;
  `ui.windowon` makes the kit's window on the first); `home=` without
  `compositor=` is refused, and without `gateway=` the home is told
  there is none. `_build/garden boot offscreen=1 incognito=1
  compositor=0 gateway=1 home=2 gpu=3 _build/apps/compositor.g.bin
  _build/apps/gateway.bin _build/apps/home.g.bin _build/apps/gpu.bin`
  puts `apps.home` on screen as a root does. Garden Home (docs/home.md)
  shows the instance's cells and, with a source cell on the line
  (`source=2 home=3 gpu=4`, `_build/apps/source.bin` third) whose graph
  `garden src import src` filled, its source graph; `garden input -f
  tests/home-live.input` walks those screens: the browser down to
  `apps.home.main`, a link in its code and back, two cells' pages, the
  gateway's Pause refused and Home's own Show Source, the thread menu,
  and the panel and the
  sidebar collapsed. With no gateway on the
  line it shows its built-in sample and keeps nothing, which is where
  its design is worked on: `./run.sh compositor=0 gpu=2 home=1 frames=200
  input=tests/home.input _build/apps/compositor.g.bin
  _build/apps/home.g.bin _build/apps/gpu.bin` writes that walk's frames:
  the thread menu, a thread's page, a cell's page and back, a
  definition's page with the sidebar collapsed, a message, a thread
  started from `main`, and the panel collapsed and brought back with the
  menu by the thread slot. Both press by position on the offscreen
  display's 1280 by 800, which `src/apps/home.g`'s header gives.
  The home keeps the threads, Garden Home's conversations with an agent
  (docs/home.md 3), in persistent roots of its own, there again at the
  next start on the same store, and the gateway relays to it what an
  agent outside asks of them (docs/m6.md 3): `garden thread list`, `read
  <thread> [<from>]`, `say [-a <author>] <thread> <text>`, `note <thread>
  <text>`, `name <thread> <text>`, `summary <thread> <text>`, `agent
  [<name>]` (the agent that answers, which Home's conversations name
  until told otherwise, or none) and `activity <thread> [<text>]` (what it does
  there now, at the conversation's foot, or that it stopped), a text
  at most 3,944 bytes, a thread or a message a line whatever its text
  holds; with no home on the line the gateway refuses them, `reason 4,
  no home answers threads`. `garden`'s flags are taken wherever they
  stand, and `--` ends them, for a text that may look like one: `garden
  thread -n <name> -- say 2 "$text"`. The agent service, `garden agent`
  (docs/m6.md 7), answers the threads: `vzrun` starts it beside every
  instance `garden boot` starts, unless its line has `service=0`, and
  beside the app by itself, with its lines in `_build/<name>.agent.log`
  or the profile's `garden.agent.log`, and ends it with the instance; it
  finds Claude Code by the login shell's PATH (or names no agent, and a
  waiting thread gets a note that Claude Code is not installed), names
  it to Home as the agent, asks
  for the threads every two seconds and gives the oldest with a waiting
  message to `claude -p` with `garden mcp graph` attached, a Claude Code
  session a thread, each tool the agent uses the thread's activity as it
  goes; it also builds and starts what Home's Run asks for
  (docs/home.md 7). `GARDEN_AGENT_HARNESS=<program>` before `garden boot`
  runs a stand-in in place of `claude`, for tests; never test with the
  real one, which costs the person's account. A message typed into Home's composer
  is so answered in its thread, the work put into the thread's session,
  `thread-<n>-work`, where Home shows it as it is written, and committed
  on the thread's ref, `thread-<n>`, which Home's Merge lands on `main`.
  `tests.threadhome`, in place of `apps.home` on the line without a
  source cell, keeps three threads in memory and serves them, a line a
  request, asking the gateway for the cells beside each, whose answer
  the gateway holds until it has relayed the home's, and takes the
  agent's name and a thread's activity, which the agent service says,
  so that the service with a stand-in harness answers its waiting
  thread; a home that refuses those two is one that shows neither, and
  the service says so once on its log and serves the threads all the
  same. `compositor=<cell>` has init give that cell the
  Display, which it finds in the first message on its boot endpoint, and `frames=<n>`
  writes the first n presented frames to `_build/frames/<n>.png` with
  their hashes on the console. `tests/framebuffer` with `compositor=0` presents
  300 frames of a moving gradient on the Display and prints when the
  first three were shown, then what their intervals were. `apps.compositor` (`src/apps/compositor.g`, the binary
  `_build/apps/compositor.g.bin`) with `compositor=0` and `tests/rects`
  beside it: the compositor (docs/m4.md 4) holds the Display,
  composites every
  client's tree into a tile, or with a home the home's alone over the
  whole display, and answers each present with a frame
  message. It draws with the GPU and with nothing else (docs/m7.md 7;
  `src/apps/compositor/gpu.g`), so a line with a compositor names a
  `gpu` cell, last so that the clients keep their indices:
  `./run.sh compositor=0 gpu=2 frames=2 _build/apps/compositor.g.bin
  _build/tests/rects.bin _build/apps/gpu.bin` has init make the
  compositor that cell's client, and the compositor draw each frame
  into a texture whose bytes arrive in the Display's frame buffer,
  which it presents: the frames of `frames=<n>` hash as those of the
  software renderer it replaced did but where a pixel's square lies
  across texels (docs/m7.md 7), frame 1 of `tests/rects`
  `ffb2597b4ca69912`. With two clients the `gpu` cell is `gpu=3`, and
  an input script goes among the words, `input=tests/clicker.input`.
  On a line without a `gpu` cell the compositor prints `compositor:
  FAILED: no GPU's cell on the line, and the compositor draws with it:
  run with gpu=<its cell> and _build/apps/gpu.bin` and exits 1.
  With `display=1` on a line with both, or `garden boot
  compositor=0 gateway=1 gpu=2 _build/apps/compositor.g.bin
  _build/apps/gateway.bin _build/apps/gpu.bin`, the compositor draws on
  the window's WebGPU surface at the screen's ticks and presents
  nothing on the Display, so that `frames=<n>` writes no frame of it;
  `garden tree` reads the same tree, and `garden shot`, `garden pixels`
  and `garden_screenshot` read the picture the compositor keeps in the
  tree object, the desktop drawn a pixel a unit when the scene comes to
  rest, 50 ms after its last frame, or as the display falls asleep:
  the PNG of a desktop at rest is byte for byte the one of the same
  scene without a window, and a shot taken while frames flow waits
  half a second and is the picture of the last rest, which it says
  (docs/m7.md 7; cell/scene.h, "The picture"). The window's size
  is then the desktop's: resize it, and the compositor says the
  surface's size and the display it lays its tiles out on, in units of
  the display's scale in pixels, which starts as the screen's pixels to
  a point, and tells its clients their tiles'; Command with `=` or `-`
  raises or lowers the scale a half, 0.5 to 4, on the memory display
  too, from 1, the shot staying a pixel a unit (docs/m7.md 7); minimize
  or cover it, and it says that the display sleeps and draws nothing
  until it says that it is awake.
  `tests/rects` draws a background, three rects, a clipped group, a disc
  image at its size and three times it and a megabyte of gradient at
  half its side, then earns every refusal a record or a resource can
  (acceptance 7) and exits; two of them are two tiles whose second
  sender's images the compositor holds already, and `frames=<n>` gives
  the PNGs and hashes to compare (docs/measurements/m4-step-4-compositor.md
  and m4-step-5-images.md). `tests/slide` beside the compositor: a rect crosses the tile in a
  second and twenty lines of text scroll inside a clipping group for
  two, the compositor drawing every frame in between; it checks 120
  frame messages' numbers and times, then shows the end without motion
  for the hash to compare (docs/m4.md 8 step 6). `tests/board` beside
  the compositor also shows its view for three seconds: a line of text
  and a thumbnail per message, in the runtime's font (cell/font.c),
  which `frames=3` captures as M4's screenshot (docs/m4.md 8 step 7).
  `tests/scenebench` beside the compositor, alone or with one or two
  `tests/hello` as busy cells, prints what an empty frame, 100 and 1,000
  rects, a full-tile image and 50 lines of text cost to composite, how
  long a present takes to be shown, and the time of a put; the
  compositor's last line has its turns after a vblank and how long
  input took to its frame's present; in a window
  `vzrun` says at the surface stream's end how long after its tick a
  frame was presented and how many bytes of the ring it was
  (docs/m7.md 7). The budget is
  1,000 rects within 4 ms (docs/m4.md 7, acceptance 11; the numbers in
  docs/measurements/m4-step-8-numbers.md). `tests/badring` beside them corrupts
  its ring's header and is dropped, the others untouched. The compositor
  exits when its last client is gone, unless a gateway is there to load
  more (docs/m6.md 5).
  `tools/corrupt.sh page <n>`, `tools/corrupt.sh node <n> [<m>]` and
  `tools/corrupt.sh super <A|B|newer> [both]` break a data page, a
  node's copy or both, or a superblock's front copy or both, of
  `_build/store.img` or of the image `-f <image>` names, between boots;
  `sv`'s commit line names where its first block went, `node at page
  <n> and <m>, pages from <p>` (docs/store.md, "Reading"). After a
  broken node copy or superblock copy the next boot reads the other
  and the counter goes on; after a broken data page or both copies of
  a node the next boot names what failed and the cell ends at its first
  access to the block (docs/m2.md 7, acceptance 4 and 5).
  `tests/board` (a graph
  of records in the heap and a 64 MiB photo space per post, committed
  together without `SYNC`; every boot posts one, waits for the event,
  opens every photo and refuses a READ-only commit; after a broken
  superblock copy the other serves and every post is there),
  `tests/bench` (the M2 numbers of docs/m2.md 7, acceptance 9; each run
  adds 576 MiB to the store image, which deleting `_build/store.img`
  wipes). `snapshot=<cell>` before the binaries commits the first GiB of
  that cell's RAM as a space of 512 blocks when it exits, writing the
  blocks that hold pages in the RAM or on the drive, unless a cell holds
  blocks of that space, it is of another size, or the cell's RAM went
  past its first GiB, which `sv` then says, and,
  on the next boot with the flag, reads the blocks that hold pages back
  and says how many verify (acceptance 10), or that it is of another
  size and not read; nothing restores it.
- **Measure:** `tests/hello` prints the synchronous and batched round-trip
  numbers. Record them per section 2.5, naming the Garden image as the host
  and the kernel's page size (4 KiB on the Mac; the Pi uses 16 KiB).
- **The store's test:** `make` builds `_build/kvtest` from `lib/kv.c`
  and `lib/test/kv_test.c` with the host clang, on a Mac its own
  (section 5), under ASan and UBSan and runs it on every build: the
  model test of docs/kv.md 6, eight seeds of
  2,000 operations each against a sorted array, with readers across
  writes, savepoints, forks, compactions and crash copies; and
  `_build/kvttest` from `lib/kvt.c` and `lib/test/kvt_test.c` the same
  way, the tree's model test of docs/kvt.md 6, with every fifth
  transaction rebuilt and compared byte for byte, forks diffed and
  merged both ways; and `_build/kvtstest` from `lib/kvts.c` and
  `lib/test/kvts_test.c`, the sync's model test of docs/kvts.md 6: two
  stores in one process pulled both ways through a pipe that fragments
  the bytes, the snapshot, the refusals and hostile frames; a library
  that fails any of them builds no app. It builds `_build/ostoretest`
  from `lib/ostore.c` and `lib/test/ostore_test.c` the same way, beside
  the rest, the model test of the object store of format version 3:
  eight seeds of 250 operations against a model of each object's pages,
  its owner and whether it is new, being deleted or held, steps of the
  walk that lets go of what is deleted among them, the device opened
  again at cuts after a single write, with the writes
  since the last sync lost at random, and with a superblock, a node, a
  free-space page, a page of the records or a data page broken, and a
  node in both its copies, whose blocks then fail by name; then the
  index grown and objects with dense nodes, each cut and broken, the
  limits and refusals, and deleting's own cases: a clone deleted while
  its original commits, an owner of a thousand, a device filled and
  emptied, the walk a step and a flush at a time, a step's bounds, and
  records forged; at every flush, every page of the records that
  changed marked for it; a core that fails it builds no `sv`. And
  `_build/schematest` from `lib/schema.c` and `lib/test/schema_test.c`,
  the same way: every truncation of valid schemas, many mutations and
  random bytes into the parse, then values converted between two forms
  of a type both ways, laid out as the host's C lays out the same
  structs, links whose targets move, an enum that gained a variant and
  a commit's conversion over the fields a program does not know.
- **The app language:** `make` also builds `_build/lang` from `lang/`
  with the host clang and runs `lang/test.sh`, whose programs in
  `lang/test/`, texts and small source trees, and the examples in
  `docs/lang.md` say what `lang fmt`, `lang full`, `lang check`, `lang
  build`, `lang hash`, `lang list`, `lang show`, `lang find` and `lang
  apps` must do, the C of every clean program
  compiled with the cell flags; a compiler that fails them builds no app.
  Each of those programs is then linked with the runtime as an app is,
  `_build/lang-link.ok`, a target of its own that a change of the
  runtime reruns without the tests; and the runtime once whole, without
  `--gc-sections`, since lld names nothing missing that only a section it
  dropped needs.
  It builds and runs `_build/graphtest` too, the source graph's model
  test (`lang/test/graph_test.c`), its writes and then its merges, under
  ASan and UBSan; `_build/numtest`, the same way, `lang/num.c`, which
  reads a decimal literal and writes a float constant's C by its own
  code rather than the C library's, against the host's `strtod`,
  `%.17g` and `fmod` (`lang/test/num_test.c`); and
  `lang/roundtrip.sh src`, the mirror's round trip: `src/` imported
  into an empty graph, exported byte for byte and imported again for
  the same root; any of them failing fails the build. `lang graph <store>
  <operation>` holds a tree in a graph in a file (docs/lang.md 2, "The
  source graph"): `open`, `put`, `replace`, `delete`, `move`, `place`,
  `import`, `commit`, `merge`, `conflicts`, `export`, `apps` (the apps
  at a ref's head, from an index every advance of the ref writes) and
  the reading operations, `src/` staying the source; a merge that leaves a merge
  session to resolve ends with status 3.
  The language's source is a tree, `src/` (docs/lang.md 2, "Namespaces
  and files"): a file is a namespace, so `src/tests/clicker.g` holds every
  definition of `tests.clicker` and its `main` is `tests.clicker.main`; a
  directory `src/tests/clicker/` would hold the namespaces under it, and
  `src/prelude.g` is the root's. A name is found in its own namespace, then in
  the enclosing ones, else it is written qualified, `scene.put`;
  there are no imports. The root's definitions are the prelude, which
  every program has. A program is a function and what it reaches: `lang
  build src tests.hello.main` prints its C and `lang check src
  tests.hello.main` its reports, whatever else the tree holds; `lang check
  src`, with no program, checks every definition of the tree, reached or
  not, and holds every function named `main` to what a build of it
  refuses, and `make` runs it in every build; `lang fmt
  src` lists the files that are not in their canonical form, every
  reference as short as still resolves, the namespace's comment at the
  top with an empty line after it, which is where an app says what it
  is, and the definitions in the order they were written, an empty line
  between two unless both are one line of one kind with no comment,
  which `tools/format.sh` rewrites on every `make`, changing no order:
  a definition is written next to what it works with, its comment
  directly before it, and a comment between definitions that an empty
  line ends is a heading for the definitions after it;
  `lang fmt src <name>` prints one definition's short form and `lang
  full src <name>` its full form, every reference as `@` and its full
  name, and `lang full src <file>` a file's. A full name,
  `@scene.put`, may be written in a file too: it names that
  definition from anywhere, whatever local or nearer definition has the
  name, and the formatter shortens it unless nothing shorter reads
  back. To read the tree, ask by name in place of opening a file
  (docs/lang.md 2, "Reading"): `lang list src tests.clicker` prints a
  namespace a line a definition, its signature and the first sentence
  of its comment, with its headings and the namespaces under it, `lang
  list src` the root's; `lang show src tests.clicker.rect` prints a
  definition and, after it, the comment and the signature of everything
  it refers to, and with a width after the name, 20 to 400 columns,
  lays them out to fit it; `lang find src put` prints the definitions of that
  name, by a full name or its last words, and under each the places
  that refer to it, as `tests.clicker.main:11`, resolved, so that a
  comment's or a local's use of the name is none. `lang hash src <name>` prints a definition's two hashes
  (docs/lang.md 2, "The two hashes"), the text hash, over the full form,
  and the code hash, over what the emitted code depends on with the
  names of types, fields, variants, constants, parameters and locals
  gone; a
  program's hash is its root function's code hash, `lang hash src
  tests.hello.main`, and `-` stands for the code hash of a function that
  is a template. `lang apps src` prints the apps of a tree: each
  constant of `App`, its program's hash, its name and its about. A
  text, `lang check file.g`,
  is definitions put into the root namespace beside the prelude: the
  compiler's tests are texts.
  An app written in the language is a namespace with a `main`,
  `src/apps/<name>.g`, and a constant of `App`, the record in
  `src/prelude.g`, that names `prog main`, which puts it in a list of
  apps (`tests.clicker.APP`): the program `apps.<name>.main`, built
  through `_build/obj/apps/<name>.g.c` and linked as a C app is, to
  `_build/apps/<name>.g.bin`; a test is the same under `tests`, from
  `src/tests/<name>.g` to `_build/tests/<name>.g.bin`, and every
  program in the language so far is one, but the compositor,
  `apps.compositor`, and the home, `apps.home`. `tests.hello` is the twin of `tests/hello.c`
  and prints the same lines (`./run.sh _build/tests/hello.g.bin`);
  `tests.panic` ends with a fault record whose ELR is the `panic`;
  `tests.tree` (the binary tree of docs/lang.md in one grow-only array,
  walked in key order), `tests.memory` (the twin of `tests/memory.c`,
  with the refusals a program meets as `None`: a `memcreate` of a size
  that is not whole pages and of more than its share holds; then an
  object of a block and sixteen pages, which the runtime maps as one
  block entry and sixteen pages, stored either side of where they meet
  and read back through a clone's mapping, and a `map` once its window
  region is full, the 2,048th of an object of 128 MiB mapped through
  clone after clone), `tests.grow`
  (1 MiB of `push` on a `buffer byte`, timed on fresh RAM, after a trim and
  with the pages mapped, then the elements read back with and without a
  bounds check; the numbers of
  docs/measurements/lang-a5-growable-values.md), `tests.mapbench` (a
  `map` timed, the first of a handle and 10,000 again, for objects of
  4 KiB to 4 MiB, each a call to `sv`; the numbers of
  docs/measurements/lang-map-syscall.md) and `tests.linkbench`
  (the check of a value's links timed against twins of the same bytes
  with numbers where the links are: three persistent roots of 65,000
  items committed in turn, 16,000 items decoded, 240 sent and received
  in the cell; with `incognito=1`, since every commit writes a megabyte;
  the numbers of docs/measurements/lang-link-check.md);
  `tests.fetch` (the coroutine example of docs/lang.md 4 in one cell: a
  server and two fetches of an `arr byte` over a reply channel, joined
  by `await a, b`), `tests.actors` (the actors example across cells:
  two workers and a cell that only waits, each a cell `spawn` started
  from this binary with handles of two channels; three results summed,
  `drop jobs` ending both workers, the drop of the third's `cell` handle
  ending it, which `sv` reports as `stopped`, and the results channel's
  close ending main's loop; a worker's own line is `exit 0` or
  `stopped`, by whether it was done when main returned), `tests.ping`
  (the twin of `tests/ping.c` and `tests/pong.c` in one binary: pong
  spawned with a READ clone of a 64 KiB Memory object and two channels,
  the pattern verified, 1,000 round trips timed; the numbers of
  docs/measurements/lang-a7-actors.md), `tests.ask` with `tests.answer`
  (two binaries on the boot Channel, `./run.sh _build/tests/ask.g.bin
  _build/tests/answer.g.bin`: each request a number and the `wchan int`
  to answer on, a capability in a typed message, three squares back,
  the answering cell's loop ended by the asking cell's exit),
  `tests.readonly` (the twin of `tests/readonly.c`: a store through the
  mapping of a `clone` of a Memory capability, a fault record, the run
  ends), `tests.closed` (a `try
  send` on a channel whose last `rchan` dropped: the failed check, then a
  fault record, the run ends), `tests.pingpong` (1,000,000 values
  between two coroutines over two unbuffered channels, timed; the
  numbers of docs/measurements/lang-a6-coroutines.md and
  lang-a6b-handles.md),
  `tests.stacksout` (a `go` loop that runs out of data stacks: the
  cell ends with the root's name and need, then a fault record),
  `tests.startfail` (a spawn waits for its cell's start: a reader
  spawns twenty cells before it reads sixteen values of 1,000 bytes that
  came unasked, reading each one's `STARTED` from behind them, then reads
  all 16,000 bytes; then a spawn whose cell ends in its start: main
  holds 120 MiB of the program's 220 and spawns a worker whose global's
  initializer makes 120 more, `probe:1 memcreate failed` and the worker's
  fault record, then main's `spawn worker: the cell ended in its start
  (faulted); sv's lines above say how` and its own) and
  `tests.cogrow` (`tests.grow`'s 1 MiB fill inside a coroutine `go`
  started, on stacks of its own; the numbers of
  docs/measurements/lang-a6b-handles.md), `tests.names` (records of a
  name and an email, each a `str`, in a buffer, docs/lang.md 3,
  "Slices": a name and a record replaced, the buffer copied, the
  original changed after, both printed, the copy as it was, and a name
  borrowed before its field was written again reading what it read),
  `tests.slicebench` (a `str` argument against an `arr byte` one, and a
  copy of a buffer of records with `str` fields against counted
  buffers; the numbers of docs/measurements/lang-a12-slices.md) and `tests.clicker` (the twin of `tests/clicker.c`, the
  compositor client in the language, on `scene` (`src/scene.g`): the
  protocol of `cell/scene.h` as
  `rec`s sent as bytes on the boot channel, `endpoint arr byte`, and
  decoded per kind, the ring written with `store`; beside the compositor
  with `input=tests/clicker.input` it prints the C clicker's transcript
  and its frames hash the same), `tests.framebuffer` (the twin of
  `tests/framebuffer.c`, the Display's holder in the language: the
  Display and the Input in the slots of init's boot messages, read as a
  record, the frame buffers mapped and painted, `frames` and `inputs`
  in one `select`; `./run.sh compositor=0 input=tests/framebuffer.input
  frames=3 _build/tests/framebuffer.g.bin` prints the C twin's lines and
  its frames hash the same), `tests.uiassets` (the kit's font and icons,
  src/ui/font.g and src/ui/icons.g, sent as resources and every glyph
  and icon put: beside the compositor as its client, `garden shot` shows
  them) and `tests.uidemo` (the kit, `ui`, alone: a sidebar of rows, a
  column that scrolls, a wrapped paragraph and a field, which `garden
  input -f tests/uidemo.input` selects, scrolls and types into; first it
  describes 2,000 elements 21 times and prints what that took, the
  numbers of docs/measurements/home-kit.md; it stays until the instance
  halts), and three that keep persistent roots,
  entries of the instance's table (docs/lang.md 3, "Persistent roots";
  docs/store.md, "A persistent root's entry"), whose runs leave the
  store changed: `tests.counter` (the twin of `tests/counter.c`: a root
  read before `main` and committed with `SYNC`, 1 on the first boot, 2
  on the next; twice on one line the second is not started, `sv` saying
  that cell 0, started under its name, holds its store with WRITE, since
  a program with a root is its store's one writer, docs/kv.md 5), `tests.uncommitted` (the twin of `tests/uncommitted.c`:
  one ahead on the next boot, not two) and `tests.settings` (a root of
  `tests.settings.brush` kept as `brush.size`, its name relative to the
  program's namespace, committed in one statement with a root of the
  program's own; `garden link` with a replicator carries such a root
  to another instance's next start), three forms of one root whose type
  changed (docs/lang.md 3, "A type that changed"), each run under one
  binary path so that they share the table, `cp
  _build/tests/userold.g.bin _build/user.bin` then `./run.sh
  _build/user.bin`: `tests.userold` (a `User` of a name and an age:
  Ann, 30 on an empty table, a year older on every later start, the
  fields of the later form kept), `tests.user` (the later form, the age
  `deprecated` and the year of birth and an email added: reads the
  earlier's entry with them zero, sets them and commits; on an empty
  table only a count of its starts, so that a replicator syncs the
  table) and `tests.userbad` (the age renamed `born`: the start ends,
  `persist user: user has age in its entry where the program has
  born`, and the entry is left for the earlier form; with `discard=0`
  before the binary, a development start, the log has `<time>:
  src/tests/userbad.g:12: warning: dropping incompatible data of type
  User for persist user (dev mode): user has age in its entry where the
  program has born` and the user is empty; `tests.chain` with
  `discard=0` on `tests.chainwide`'s object gets a new, empty one); `garden boot -n
  a gateway=0 replicator=1 _build/apps/gateway.bin
  _build/apps/replicator.bin`, the same as `b`, `garden link -w <s> a
  b`, `tests.userold` loaded on `a` and `tests.user` on `b`, whose
  first start makes its table a tree, then the two in turn: each reads
  the other's entry; and six whose roots are not
  fixed-size, each an object of its own, a space mapped in the high
  half that grows as the root does (docs/lang.md 3; docs/store.md, "A
  persistent root's object"): `tests.chain` (a list of 100,000 more
  entries a boot, each linked to the one before, committed, then walked
  back by its links at the next start; the first start makes the
  object), `tests.chainwide` (its later form, each entry a weight and the
  chain a count before the entries, run under one binary path with it,
  `cp _build/tests/chain.g.bin _build/chain.bin`, two starts, then the
  same with `chainwide`: the start rewrites the object, `persist chain:
  its object rewritten from an earlier form, 200000 elements, 6400024
  bytes, in 63.7 ms`, and walks the chain back by its links; `tests.chain`
  after it ends, `its object is of a later form than this program's`),
  `tests.growlost` (its twin that grows 3.2 MB past its commit
  and finds the committed length at the next start), `tests.sized` (an
  `arr`, a `packed` enum and an enum holding an `arr` beside a
  fixed-size root, all four committed in one statement and printed at
  the next start), `tests.rootlimit` (with `incognito=1`: one of 32
  roots, each a 56th of the space slots the store leaves, grown until
  `persist r0: grew past its run of 55 blocks of 2 MiB` and a fault
  record) and `tests.rootgrow` (with `incognito=1`: `tests.grow`'s
  megabyte of `push` on a persistent `buffer byte`, into blocks the space
  did not have, over blocks clean since a commit and over blocks
  written since, and a commit with `SYNC` after each; the numbers of
  docs/measurements/lang-a8b-growable-roots.md); and two whose spawned
  cells keep roots of their own, each in the table `sv` names by the
  cell's name, its spawner's, `.` and a word (docs/lang.md 4,
  "Actors"): `tests.spawncount` (its cell's count and the count of a
  cell spawned as `fred`, `<binary path>.fred`, each its own, one more
  on every boot; a second spawn under `fred` while fred lives is
  `None`, and one after fred ended, which the close of its channel
  says, finds fred's count; a cell spawned with no name given, named
  by its namespace's last word, `spawncount`, keeping a root that is an
  object; four workers that reach no root and have no name; with a store
  image of its own or `incognito=1`) and `tests.spawnbench` (twenty
  spawns that name no cell and twenty under one name, each timed to its
  cell's start; the numbers of docs/measurements/lang-a8g-spawn-names.md).
  `garden boot -n a gateway=0 replicator=1 _build/apps/gateway.bin
  _build/apps/replicator.bin`, the same as `b`, and `garden link -w <s>
  a b` carry a spawned cell's table to the other Garden, whose program
  under the same path names it alike. Under `fork=` a
  program whose forked table names an object ends at its start, `its
  object is not on this machine`, since the fork does not copy the
  object nor own it, and a development start, `discard=`, gives the root
  a new one in the fork; a spawned cell is never forked, so
  under `fork=` a named cell's table changes for good where its
  spawner's fork does not. The C apps stay beside their twins
  until the language is stable; the compositor is in the language alone
  (docs/m7.md decisions 5 and 16).

Keep the codebase small, direct and easy to audit. Prefer a hundred lines you
can read in one sitting to a dependency.

## 5) Code constraints

- Strict C11 (`-std=c11`, freestanding) and aarch64 assembly.
  `-ffreestanding -nostdlib -fno-builtin -fno-stack-protector`. No libc, no
  compiler-rt, no third-party code. If a builtin like `memcpy` is needed, write
  it in `cell/` or `sv/`.
- Build dependencies beyond clang, lld and llvm-objcopy, accepted for now
  and to be replaced by tools we build ourselves. All on the Mac, all
  checked up front by the script that needs them, which names the package
  when one is missing:
  - For everything (`Makefile`): GNU make 4 from Homebrew (`make`, which
    installs it as `gmake`, and as `make` under
    `/opt/homebrew/opt/make/libexec/gnubin`). macOS ships make 3.81, which
    compares file times in whole seconds: a source edited in the second
    its binary was built is not rebuilt, and nothing says so. The
    `Makefile` refuses it by version.
  - For the kernel (`linux/build.sh`): the same GNU make, which the
    kernel needs too, and GNU sed from Homebrew (`gnu-sed`; the kernel's
    `arch/arm64/tools/gen-kernel-hwcaps.sh` uses GNU sed's `\+`, which
    BSD sed turns into a silently wrong header); flex and bison as
    shipped with the Xcode Command Line Tools; `curl`, `shasum` and
    `hdiutil` from macOS. Homebrew LLVM ships lld as its own formula
    (`lld`), which has to be the same version: a `brew upgrade` of one
    without the other leaves `ld.lld` unable to load. The kernel's host programs also include three libc headers
    macOS lacks, which `linux/host/` provides: `byteswap.h`, `endian.h`,
    and an `elf.h` that is the kernel's own UAPI `<linux/elf.h>` plus the
    few names it lacks (the tree's `include/uapi` is on `HOSTCFLAGS` for
    it), plus four host-only defines explained in the script. No patch to
    the kernel.
  - For the app language's compiler and the store's tests (`Makefile`):
    the `clang` that `xcrun` finds, Xcode's or the Xcode Command Line
    Tools', with its ASan and UBSan runtimes. Homebrew LLVM's clang
    builds everything that runs in the VM and could build these too, but
    a program under its ASan runtime takes 40 to 50 ms longer to start
    and end on a Mac with Apple silicon, and a build runs the compiler
    450 times (docs/measurements/host-asan-start.md).
  - For the VZ runner and `garden` (`Makefile`): `swiftc`, `codesign` and,
    for the runner's one C file and its one C++ file, that `clang` and
    its `clang++`; and `curl` and `shasum` from macOS,
    with the network once, for the Dawn package the runner links: 2.9 MB
    from the address in `deps/dawn/package`, checked against the SHA-256
    beside it, unpacked under `_build/deps/` (docs/m7.md 2). And for
    the app's icon, `host/macos/Garden.icon`, `actool`, which is Xcode's
    and not the Command Line Tools', of Xcode 26 or later: without it
    `make` builds the bundle without its icon and says so.
  - For a `Garden.app` that runs by itself (`host/macos/package.sh`),
    run by hand and never by `make`: the icon, so Xcode's `actool`, and
    `tar`, `ditto` and `codesign` from macOS; it boots an instance to
    make the first disk, so it needs what a run needs. And for one that
    another Mac opens (`host/macos/notarize.sh`), the same way:
    `codesign`, `ditto` and `spctl` from
    macOS, `notarytool` and `stapler` from the Xcode Command Line
    Tools, a Developer ID
    Application certificate in the keychain, a keychain profile of
    `notarytool`'s for the Apple account, and the network: the app is
    sent to Apple's notary service.
  - For the Dawn package itself (`deps/dawn/build.sh`), run by hand and only
    when the pinned Dawn or a patch to it (`deps/dawn/*.patch`) changes,
    never by `make`: `cmake` and `ninja` from
    Homebrew, `git` and `python3` from macOS, and the network for Dawn's
    sources, 1.3 GB. It prints how to publish what it built.
  - Nothing else.
- The cell runtime is compiled with `-mgeneral-regs-only`; apps may use SIMD.
- Code that runs before the MMU is on is written in assembly or compiled with
  `-mstrict-align` in its own file.
- All constants of the guest memory map and the ring live in `cell/sys.h` with
  a comment saying why the value is what it is.
- Pointers crossing the cell boundary are IPAs, carried as `uint64_t`, never
  as C pointers, and are bounds-checked by `sv` before use.
- The project is named Garden, and so are the repository directory
  (`~/playbit/garden`) and the virtio-fs share tag.
