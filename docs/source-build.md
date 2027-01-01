# G2 · compiling inside Garden

The [native G compiler](../src/sys/compiler/guest.g) builds applications
and selectable runtimes in a fresh Garden cell on each miss. Source
independently checks the graph, prepares the input and verifies the
result. Init owns the executable cache and decides what runs. The Makefile
builds the [image's G programs](running.md#g-programs) with the same compiler
in a [minimal Garden VM](#building-outside-garden). A running installation
already supplies its own execution environment.

## Verified installations

Compilation is an ordinary computation by a Garden program. Its caller
decides whether to trust and use the result. An installation makes that
decision from the exact bytes it booted, and it can do so without a
compiler. A map appliance keeps running its approved selection after I
omit the compiler altogether.

Three decisions stay separate.

1. **What can I run?** Start the exact [prepared program](system.md#prepared-programs)
   with the caller's grants. A staged boot already has its required bytes.
2. **What may I reuse?** Init checks the [authenticated binding](#from-clicker-to-an-executable)
   for program P and toolchain T, then the actual executable B on fill.
   Authentication, collection and the approval of installed services need
   the installation's key and no compiler. Without the key init withholds
   the grant and refuses a sweep that needs unverified edges.
3. **What may I publish?** Only a checked result that the approved Source
   returns on its private Channel enters the trusted cache. A miss without
   a compiler names the missing build and leaves the working selection.

**Boot.** `cachekey=` on the kernel's line makes a boot a verified
installation. `saved` takes the installation's key from the runner, or on
an installed Pi from the private file beside its store. `new` makes one for
a store that ends with the boot, as in a browser tab or on a disposable Pi.
A damaged saved key is never replaced by a new one, which would refuse
every kept build. On the Mac the boot goes on without the grant. On an
installed Pi it ends, for a missing key too. On the Mac a missing key means
a new installation and the runner makes one, so restore a disk together
with its key. A disposable card built with `PI5_STORE=1` keeps
its store and still gets a new key, so each boot builds its programs again.

The image carries [`/build-grants`](../cell/sys.h), `struct sys_manifest`:
the digests of Bedrock, init, Source, the offline first cell and the
compiler, the G code hashes of the gateway, vault and clipboard, and flags.
Bedrock checks itself and init against it, then sends init one
`SYS_BOOT_INSTALLATION` with the manifest and the key. The key stays in
init's memory, out of the manifest, Source, compiler inputs and cache rows.
A boot without `cachekey=`, or with another init, has no grant and no
compiler. A [root on its own](running.md#a-root-on-its-own), such as one
test or a batch compiler, needs none of this and boots without a manifest.

**An omitted compiler.** The flag `SYS_MANIFEST_COMPILER` says that the
image carries `/compiler`. With it set, Bedrock ends the boot if the bytes
are missing or differ from the digest. With it clear, the installation
omits its compiler on purpose. The digest stays in the manifest either way,
so T and every kept build stay valid.

```mermaid
sequenceDiagram
  participant R as Runner or SD card
  participant B as Bedrock
  participant I as Init
  participant S as Approved Source
  B->>B: Check itself and init against the manifest
  R-->>B: Installation key
  B->>I: INSTALLATION: manifest, key, compiler if the image has one
  I->>I: T from the manifest's Source and compiler
  I->>I: Check the bytes of the Source it starts
  I->>S: BUILD: T and the job Channel
  Note over I,S: Another Source gets no job Channel
```

On the Mac the runner boots private copies of the kernel and initramfs
that it has checked against the bundle's manifest, admits only known boot
options and gives the 32-byte key on console port 8. An altered image boots
without the key. While a boot is a verified installation it executes only
the Bedrock of its manifest, including on a boot-slot restart. A root that
requires another Bedrock needs a fresh VM without `cachekey=`.

Init checks the private executable object of the selected source role
against the manifest and starts the source cell from those same bytes. This
applies to the binary selected by `source=` on a direct boot and to the
Source object loaded from current, good or trial, including the content
leaf of a G desktop. A Source that differs gets no job Channel. Init says so
on the console, and an attempted build names it among the possible causes.
Restart and fallback repeat the checks.

For a source slot init authenticates the owner's
[approval of the whole selection](system.md#approving-a-system-on-one-instance)
and compares each service's code with the manifest's gateway, vault and
clipboard. Only then does a service receive the application management
channel, vault unlock port or native clipboard device. This reads no build
record. Collection still retains those records while a slot names the
corresponding services. Across VM launches the approval requires the same
persistent profile key.
[Boot-slot selection](../bedrock/boot.c)
· [Root binaries and role wiring](../apps/init.c)

## A build

The normal and packaged images carry the G compiler as a
[program of its own](#selecting-the-compiler). Source embeds the ordered
support objects, bootstrap page and target descriptor. The optional
[browser compiler image](web.md#compiling-in-the-browser) uses the web
target's instruction set.

Apps and the gateway may ask for a program by identity. After checking
the root and its direct start requirements, [Source](../apps/source_native.h)
has init start the compiler with read-only Memory and one reply Channel. A 104-byte
header describes the target, request kind, input lengths and any selected
runtime. The payload contains the root and its length-prefixed immutable
records, followed by the default page when needed and the link objects.
A standalone runtime uses three roots and the union of their records.
The compiler receives no handle for the source graph or cache.

Source waits for both the reply and successful child exit. A successful
reply carries the length and a Memory object that Source can read and
pass on. Source maps it
frozen, which Bedrock refuses while anything can still write it. The
compiler's own handles are gone before its exit status is readable.
Source checks the size, hashes the bytes once and verifies the program
and blob metadata, all in place. It keeps the Memory until the request
is answered, then drops it, whether the build succeeded or not. For an
explicit build that is once the gateway has taken the last bytes.
Diagnostic replies carry no capability. Errors, a full
completion queue or deadline expiry release the job without publishing.
The job budget is 120 seconds.

Init accepts build results on its private Channel
to that source cell. The same message carries the compiler's Memory.
Init makes the frozen check again, copies the bytes into the binary's
Space and hashes that copy, which has to match Source's result. It then
drops its handle. A new runtime goes to init the same way.
[The exchange](../cell/build_cache.h)

For the first launch init reads the binary back from the store. Copying it
from init's checked draft would save 4 ms for Home. Keeping the compiler's
output would hold 4 MiB for every small program.
[Measured on Dec 29](measurements/first-launch-object.md)

The Memory stays charged to the share the compiler ran in until both
have dropped it, and Bedrock starts no new root in that slot before then.
Source serves one request at a time, so a slow client keeps one such
Memory, or one object of init's pool for a cache hit. Init's pool evicts
other objects meanwhile. Each build also uses about 6 MiB of init's and of
Source's window addresses, of which a cell has 256 GiB for its life.

```mermaid
sequenceDiagram
  participant I as Init
  participant S as Source cell
  participant G as G compiler
  I->>S: Grant the job Channel and T
  I->>I: Lookup code hash and active toolchain
  alt Cache miss
    I->>S: Build this code hash
    S->>S: Resolve frozen graph root, check hash and record starts
    S->>I: Job with a read-only snapshot and target inputs
    I->>G: Start the approved Program on the Job
    I-->>S: Cell
    G-->>S: Memory with the binary, or diagnostic
    S->>S: Verify child exit, frozen Memory and result
    S-->>I: Checked result, starts and the Memory, or diagnostic
    I->>I: Check frozen, copy into the binary's Space, hash, drop
  end
  alt Verified executable available
    I->>I: Verify on fill, start with caller's label and wiring
  else Build or verification failed
    I-->>I: Complete the request with its hash and reason
  end
```

Once the tree is resolved, the source cell reuses 36 MiB of its graph
workspace for canonical source, the compiler's input. The checker
and compiler passes stay live beside it. Init and Source use `SYS_OP_CLOCK`
for build deadlines and [wait for new arrivals](m3.md#2-waiting-and-waking)
while leaving unrelated events queued for their normal handlers. Requests
that arrive during a build are answered BUSY.
[Cold Home measurements](measurements/cold-home-builds.md)

A program that reaches [raw code](lang.md#raw-code) fails its check.
If a future language change admits inline assembly, the checker must
parse it against an explicit allow-list of instructions, operands and directives.
The emitter serializes the checked forms and writes only its fixed C
includes. File-reading directives such as `.incbin` and `.include`,
unknown directives, and text that could introduce another statement
must fail the check before C emission.

## Building outside Garden

`gmake native-seed` builds the smallest Garden that can run the G
compiler. [`native-build.py`](../tools/native-build.py) boots it once and
compiles a batch of programs from one source tree.

```sh
gmake native-seed
python3 tools/native-build.py --tree src --out _build/programs tests.hello.main sys.home.main
```

Each root leaves `ROOT.bin` or `ROOT.err`, never both. The command exits
0 if all were built, 1 if any was refused and 2 if the VM or the driver
failed. After a failure a root that had not finished has neither file.
A VM that [stalls before Bedrock is up](vzrun.md#8-the-time-port) has done
nothing yet, so the driver starts another, twice at most.
`--inputs` selects the target by its descriptor, runtime page and
ordered objects. The web build uses the same Mac VM.

```mermaid
flowchart LR
    T["Source tree"] -->|"its .g files"| D["native-build.py"]
    I["target.bin, runtime.bin, sdk"] --> D
    subgraph VM["Garden VM, one for the batch"]
        P["batch cell"] -->|"the files once, then names"| S["prepare: the whole tree"]
        S -->|"Hello's records"| C1["compile: Hello"]
        S -->|"Home's records"| C2["compile: Home"]
    end
    P -->|"target, page and objects, one Memory"| C1 & C2
    D <-->|"peer port: files, names, answers"| P
    D -->|"written aside, then renamed"| O["ROOT.bin or ROOT.err"]
```

One cell [prepares the source](#preparing-source-in-g) of every root
from the files. The [batch cell](../tools/compiler/batch.g) gives every job a fresh
[compiler](../src/sys/compiler/guest.g) in a cell with the program's records,
the target inputs that all jobs share, both read-only, and one reply Channel.
A refusal, a fault or a passed deadline costs only that job. The caller checks
the program's writer interface. The framing around it belongs to the two files and is no interface. A cell
that runs out of memory fails the batch, since that says nothing about
the program. So does a fault of the cell that prepares the source, or its
silence for a minute longer than a job's deadline. The driver checks only
sizes. Its caller admits each binary against the checked program, as Source
does.

### Keeping the VM between builds

With `GARDEN_KEEP_COMPILER=1`, [`tools/programs.py`](../tools/programs.py) leaves its VM
up, and the next build with that setting compiles in it. This
[saves the start of a VM](measurements/kept-compiler-vm.md) for each build after
the first. Every batch still brings its whole source tree and target inputs, and
every program compiles in a cell of its own. Nothing of one batch is left for the next.

```sh
export GARDEN_KEEP_COMPILER=1
```

```mermaid
flowchart TD
    B["Build"] --> L{"Is another build<br/>using the kept VM?"}
    L -->|yes| O["A VM for this build alone"]
    L -->|no| D{"Was it made of this<br/>image, kernel, runner,<br/>driver and size?"}
    D -->|no, or it has ended| N["End it, start one"]
    D -->|yes| S["Send the tree and the names"]
    N --> S
    S -->|"every program built"| K["Keep it, ten minutes at most"]
    S -->|"one refused, a failure,<br/>or the build is killed"| E["It ends"]
```

- **There is one** for each person, which all worktrees use in turn. Its record is the file
  `vm` in the directory of the [shared programs](#programs-shared-between-worktrees), so
  there is none without that directory. A lock on the record is held by the build that
  uses the VM.
- **The compiler is this checkout's.** The record holds a digest of all that the VM
  was started from. A VM with any other digest is ended and replaced. So two worktrees with
  different compilers that build in turn gain nothing.
- **A refusal ends the VM.** A cell that ran out of memory looks like one with a fault,
  and only the console of a VM that has ended tells them apart.
  `lang check` has refused most wrong programs before the VM sees them.
- **A build that is killed** takes the VM with it, as without this setting.
- **Left alone**, the VM ends ten minutes after its last batch, and in any case a day after
  it started. It holds half a GiB to one GiB until then. Its directory in `/tmp`, one
  or two MiB, stays until the next build with this setting. If the directory of the
  shared programs is deleted, no build finds that VM again. It still ends by itself, but
  its directory stays.

`tools/native-build.py --keep FILE` does the same with a record of your own.

### What determines a result

The same files under the tree and the same tools give the same bytes. The path
of the tree, the other roots and their order, `--jobs` and `--deadline` do not
matter. The bytes behind an asset ID are no input. The build never reads them.

A cache can look further. A `ROOT.bin` can stand in for a new build if all of
these are the same:

| Input | Compare | Why |
|---|---|---|
| The program | The first line that `lang check src ROOT FILE` writes: code hash and boot type | Covers the definitions it reaches, its asset IDs and every `sourceof` hash |
| Programs it starts | The other lines, one for each | The code hash covers them too. The caller has to have them. |
| The compiler | `batch.bin`, built from this checkout | It knows the prelude's printers by their source hash |
| The target | `target.bin`, `linker/runtime.bin` | The page's digest is in the binary |
| The objects | `guest/sdk`, all bytes in their order | Two objects swapped give another binary |

**It is an equivalent program, not always the same bytes.** The code hash
[leaves out](lang.md#the-two-hashes) which of two equal definitions a program uses, and the
name of a type that it persists. The compiler emits code for each of the two,
and stores the name for the warning about data it drops. So check a cached
binary against the digest noted when it was built, not against a new build. To
compare two builders, give them the same files.

The code hash also leaves out comments, the names of locals, fields and
variants, and definitions the program does not reach. They count where the
program keeps them: all the text of what `sourceof` names and of what that
reaches, comments included, and the field and variant names of a persisted type.

**The compiler has to be from this checkout.** With an older one, a comment
changed in a prelude printer leaves every compared input the same, but a program
that uses the printer is refused with `unsupported prelude printer`.

**A diagnostic has no identity.** `lang check` gives none for a refused
program. Compile it again. Two more things to know about `ROOT.err`:

- A tree that does not parse, a duplicate name, a bad blob ID or a file name
  that is no namespace refuses every root, whichever file it is in.
  `lang check` refuses them all too. Such a report can hold the tree's path.
- `the compiler cell passed its deadline`, `faulted`, `could not start` and
  `ended without a result` describe the run. Never keep them.

[`tests/compiler/edit.py`](../tests/compiler/edit.py) builds twelve small
programs before and after one edit and checks what the edit, another place,
job count, deadline, order of roots and order of objects do to each result.
Two of them keep their identity and get other bytes. With `--out DIR` it keeps
both trees, the results and the digest of every input and output for another
builder to reproduce.

### What the seed is made of

The image has seven entries: `/init`, `/cell`, `/first`, `/batch`, `/dev`,
`/dev/console` and `/proc`. The disk is an empty sparse file for each run. There is no network,
shared directory, store, key, build grant or resource catalog. The retained
compiler is the only G program among the inputs. Not among them are the generated `sys.platform`
and `src/c` files that a full image adds to the source tree.

| Part | Built from | Still uses C for |
|---|---|---|
| Kernel, `gen_init_cpio` | [Pinned Linux package](../linux/package) | All of it |
| Runner `vzrun` | [Swift and C++](../host/macos/main.swift), pinned Dawn, signed to use Virtualization | [`gpuring.c`](../host/macos/gpuring.c), and C++ for the Dawn bridge |
| `/init`, Bedrock | [`bedrock/`](../bedrock/main.c), [`dhcp.c`](../linux/dhcp.c), `lib/sha256.c`, `lib/ostore.c` | All of it, with assembly |
| `/cell`, the launcher | [`linux/cell/`](../linux/cell/) | All of it, with assembly |
| `/first`, init | [`apps/init.c`](../apps/init.c) | All of it. It passes the peer port to the batch cell. |
| `/batch`, compiler and parent | [`batch.g`](../tools/compiler/batch.g), [`sys.compiler`](../src/sys/compiler/) | Nothing of its own. The [retained seed](#the-retained-seed) compiles it. |
| Cell runtime and support objects | [`cell/`](../cell/), `lib/`, [`lang/native/`](../lang/native/) | All of it, with assembly. Every program built gets them, `/batch` too. |
| Bootstrap runtime page | [`cell/runtime/mem.c`](../cell/runtime/mem.c) | All of it. It goes into every program. |
| Target descriptor | [`target.c`](../lang/native/target.c) | 34 bytes of constants |
| Host tests | Tests of `bedrock/` and `lib/` that these parts wait for | All of them. None is in the image. |

Run [`tests/compiler/batch.py`](../tests/compiler/batch.py) to check the
image along with faults, hangs, refusals and a killed VM.

### Programs shared between worktrees

[`tools/programs.py`](../tools/programs.py) builds Garden's own programs
and the tests. A second worktree at the same source boots no compiler. It
takes what the first one built from `~/Library/Caches/garden-programs`.

```mermaid
flowchart TD
    S["Copy of the G files,<br/>lang sources: one source hash per program"] --> K["Key: source hash, compiler, target,<br/>objects, runtime page, driver"]
    K --> L{"Receipt beside<br/>the binary?"}
    L -->|same| Done["Left alone"]
    L -->|other| C["lang check, all from one reading:<br/>identity, requirements"]
    C --> H{"Entry in<br/>the cache?"}
    H -->|"whole, and the program lang checked"| P["Published in this tree"]
    H -->|no| T["Wait for a build turn, look again"]
    T --> V["One VM for all that is missing"]
    V -->|"admitted, compiler unchanged"| E["Added to the cache"]
    V --> P
```

- **The key** holds the [bound source hash](lang.md#source-identity), which
  covers names, comments and `sourceof`. A code hash is not enough. Renaming
  the type of a persistent root keeps the code hash and changes the binary.
  So a comment rebuilds the programs that reach it, once for all worktrees.
  The driver reads the tree and the compiler prepares the source, so both are
  in the key. `lang sources` must give the hash that the compiler finds.
- **An entry** is one file, a digest and the image, that appears whole. A
  reader checks the digest, and `programs.py` that the image is the program
  `lang check` found. Anything else is a miss, and is built and replaced.
- **The cache** takes at most 1 GiB. A writer first removes the entries that
  were unused for longest. It can be deleted at any time.
- **An edit during a build** waits for the next run. The key, the check and the
  program all come from one copy of the G files that the run makes first.
- **Passed checks** of `gmake test-host` are entries too. The key is the check's
  program and arguments, and the image is the path of the tree it passed in
  ([`tools/check-once.py`](../tools/check-once.py)).
- **Two batches** of these programs at most compile at a time for each person.
  A turn is a file lock, which the kernel ends with its holder. A batch takes
  the turn that its smallest missing key picks, so two worktrees that miss the
  same programs take the same one. The second looks in the cache again and
  compiles only what is still missing. Batches with nothing in common wait for
  each other half of the time. One turn for all took the same CPU and longer.
  A build of one program does not wait, nor does a build without the cache or
  `tools/native-build.py` run by itself.
- **Trust** stays within one person's account. The directory is closed to others
  and is refused if it is not. A receipt is a development build's. It gives an
  installed Garden no reason to run a program, which init still
  [checks and publishes](#verified-installations) by itself.

Set `GARDEN_PROGRAM_CACHE` to a directory to use that one, or to nothing for a
build from this tree alone. CI does this. `tools/programs.py` then builds the
programs that came from the cache again. Make asks it only after a change, so
remove `_build/*.programs` first in a tree that is built already. [Measurements](measurements/program-cache.md)

### The retained seed

The compiler is written in G, so a clean checkout needs a compiler
to begin with. [`tools/compiler/package`](../tools/compiler/package) pins one
by SHA-256. It is the `image.cpio` of an earlier checkout, 3.0 MB, with a
`/batch` that compiled itself to the same bytes. The build boots that
image to compile this checkout's `batch.main`, puts the result in this
checkout's image, and uses that for every other program.

```mermaid
flowchart LR
    P["package: url, sha256"] --> V{"digest matches?"}
    A["blob cache or blob.garden"] --> V
    V -->|no| X["stop"]
    V -->|yes| R["retained image: its Bedrock, its compiler"]
    S["this checkout's compiler source, runtime and objects"] --> R
    R -->|batch.main| I["this checkout's image: its Bedrock, its compiler"]
    I --> G["Hello, Home, every program"]
```

The pin covers the whole image because a compiler binary runs only on
the foundation it was built for. Bedrock refuses a binary linked
against another runtime page, and that page changes with its source and
with the version of Clang. With its own Bedrock the seed runs whatever
this checkout does to the ABI. What it shares with the checkout is the kernel, the
runner's boot line, the framing between `batch.g` and `native-build.py`,
the target inputs and the language.

An edit of the compiler costs one build by the seed. An edit of any
other program costs none. `batch.bin` keeps its time when its bytes stay
the same, so the programs it built stay too. A person's edit is
compiled once. It is not rebuilt with itself until it becomes a seed.

**When the seed cannot be used** the build stops and keeps the compiler it had.
It never falls back to C. [`tests/compiler/seed.py`](../tests/compiler/seed.py)
causes each of these:

| Cause | What the build says |
|---|---|
| Not in the cache and no network | `cannot get the compiler seed` and its digest |
| Other bytes than the pin names | The two digests, or `is not the seed` for a damaged local file |
| A `/batch` that its Bedrock refuses | Bedrock's reason |
| Another framing | `the compiler image speaks another protocol` |
| A language or binary format it does not know | The compiler's diagnostic for `batch.main` |

**Offline.** `GARDEN_BLOB_CACHE` names a directory that holds each pinned
download under its SHA-256. Build once with it on a connected Mac and take the
directory along with the checkout. `gmake native-seed` then needs the
seed, [Linux](../linux/package) and [Dawn](../deps/dawn/package) from it, and
Homebrew's LLVM and lld on the Mac. Keep the directory of a release for as
long as someone may want to rebuild it.

**Advancing the pin** is a change of its own. Do it when the compiler should
be built with something newer, not for each edit.

1. On a commit of main, run `python3 tools/compiler/release.py`. It
   rebuilds the compiler with itself until the bytes repeat, keeps the
   image in `_build/deps` and writes the pin.
2. Run `gmake native-seed`, `python3 tests/compiler/seed.py --rebuild`,
   `python3 tests/compiler/batch.py` and the
   [native compiler suites](running.md#native-g-compiler).
3. Publish the image at the address in the pin, and commit the pin. The
   review of that commit is the approval. A second person or
   Mac can repeat step 1 at `revision` with the same Clang and LLD and compare the digest.

Published seeds stay. To go back, restore the earlier pin. The pin's
own history in git is the list of seeds, and `package` at a seed's
`revision` names the seed before it. The first one was
[built through C](measurements/retained-seed.md). It takes source prepared
by a C program that is gone, so it works only in checkouts that pin it.

**A change the seed cannot follow** goes in steps, so that some seed can
always compile the checkout.

- *New syntax.* Teach the compiler to read it in a change that does not use
  it yet. Advance the pin to that. Then use it in the compiler's own sources.
- *Binary format, a renamed word or target inputs.* Keep the
  foundation and all other sources as they were, change only the compiler
  and run `gmake native-seed`. That compiler still runs there and already
  reads and writes the new form, so it can no longer rebuild itself there. Pin its
  `image.cpio` as it is, from a commit that stays reachable. The complete
  change builds with that seed. Advance the pin once it has landed.
- *Framing, boot line or kernel.* Make the new driver or kernel work with
  the old seed, advance the pin, then remove what only the old seed used.

An edit of the ABI or the runtime that leaves these alone needs nothing.
[Trials](measurements/retained-seed.md#incompatible-changes) went through such
an edit, a new header layout and a renamed word.

## Selecting the compiler

The installed compiler is the ordinary program
`sys.compiler.guest.compile_job`. The [build](../lang/native/native.mk)
compiles it in the [minimal VM](#building-outside-garden) from the
compiler's own sources, so it depends on no application and not on the
generated `sys.platform`. An image carries the binary as `/compiler`
beside `/build-grants`, unless its manifest omits it. It starts without a build,
so an evicted program compiles again offline.

```mermaid
flowchart LR
  F["/compiler"] -->|"bytes match the manifest"| B[Bedrock]
  B -->|"SYS_BOOT_INSTALLATION: frozen bytes"| I[Init]
  I -->|"IMAGE and SELECT, once a boot"| P[Program]
  S[Source] -->|"Job: read-only request, reply writer"| I
  P --> C["#compiler"]
  I -->|"temporary heap and store, own share"| C
  I -->|Cell| S
  C -->|"read-only binary or diagnostic"| S
```

If the manifest says that the image has a compiler, Bedrock refuses to boot
when the file is missing or differs from its digest. Init copies the bytes
once into Memory of its own that nobody can write and [prepares a
Program](system.md#prepared-programs) under the manifest's digest, which
Bedrock checks against that Memory.
The digest enters the [toolchain identity](#from-clicker-to-an-executable), so another
compiler never answers from this one's cache rows. An older image brings
its own compiler, and the rows built with it count again.

Source holds neither the Program nor the Instance. It sends each Job to
init on their private Channel, and init starts that Program and nothing
else. The Cell goes to Source, whose drop ends the compiler. A job
therefore ends with its deadline, a refusal or Source itself.

The compiler runs on its own share of memory. Its heap and store are
[temporary Spaces](store.md) without a label or an owner. They end with
the cell or at recovery and are never replicated. A child of Source would
get two Spaces under the source graph's store that stay for each compiler
version and carry one job's leavings to the next.

## Preparing source in G

[`sys.compiler.prepare`](../src/sys/compiler/prepare.g) reads an immutable
directory and gives the source records of a program, with no graph or
store in between. Its input is the files as
[`source_file` frames](../lang/mirror_format.h), the format that Source
takes a [project revision](revisions.md) in. Its output is the records of
[Source packs](source-pack.md), under the same identities.

```mermaid
flowchart LR
    F["Files as frames"] --> P["Parse and declare every file"]
    P --> W["From the root, bind and write<br/>each definition it reaches"]
    W -->|"text and edges"| G["Hash each group of definitions<br/>that need each other"]
    G --> R["Records of the closure"]
    P -.->|"syntax or declaration error"| X["Every root refused"]
    W -.->|"a use that names nothing"| Y["This root refused"]
```

The frontend that checks programs parses, declares and binds the names.
Preparing adds the stored text, in which each name is written absolute,
and the hash of each group. Roots share what they both reach.

**Preparing is no check.** Every file is parsed, and every definition
declared, because what a name means depends on all the names around it.
An error there refuses every root. A definition that no root reaches is
not bound, so an unknown name in it goes unseen. An unknown name in one
that is reached stays as written, for the compiler to report. Run
`_build/lang check src`, or the G [frontend](../tests/compiler/frontend.py),
to check a whole tree.

**A checkout** is sent by the driver above. A change of one file sends
and reads the tree again. [Measurements](measurements/current/source-preparation.md)

**The compiler's own source** takes the same path. `/batch` holds the
reader, and the [retained seed](#the-retained-seed) has one too. So
`gmake native-seed` prepares and compiles `batch.main` as it does any program.

**A project revision inside Garden** still goes through Source's graph.
Its frames can also hold `bindings`, the hashes of dependencies outside the
directory, and files that a constant names as `blob "./path"`. The G
reader refuses both, and Source has yet to call it. Mutable editing and
Source's own admission of a binary stay separate from it.

Run [`tests/compiler/prepare.py`](../tests/compiler/prepare.py) after a
change to the frontend. It compares every definition of `src/` and of the
compiler's tree, small trees and each compiler test text with the C graph.

### Load namespaces on demand

**M14 design, after the whole-directory reader above.** I add a million
lines of games to my project. Running `tests.hello.main` should still
read about as much source as before. I can even leave a syntax error
in a game while working on Hello. A project can exceed the memory of
the machine running one of its programs.

**Parse a file when consulted. Bind a definition when reached. Compile
the resulting immutable program.** Keep the ordinary parser and the
[source records](source-pack.md) that a fresh compiler cell already
reads. The [measured difference](measurements/namespace-inputs.md)
between reached definitions and their containing files makes this a
useful granularity to try first.

```mermaid
flowchart TD
    R["Run games.pong.main at revision R"] --> P["Parse games/pong.g"]
    P --> B["Bind main"]
    B --> Q["Resolve physics.speed in its scope"]
    Q -->|Consult enclosing names at R| N["Read declarations as needed"]
    N -->|Found games.physics| F["Parse games/physics.g"]
    F --> D["Bind speed and follow further references"]
    D --> S["Canonical definitions and recursive groups"]
    S --> C["Existing compiler cell"]
```

1. Pin one [directory revision](file_system_plan.md#what-a-revision-selects),
   its source root, language and external bindings. Resolve every file,
   directory entry, absent name and symbolic asset in that view. A save
   during preparation affects the next revision. A missing required
   object, denied read or conflict cannot mean “try an outer name”.
2. Use the [namespace rules](source.md#2-the-language-namespaces-and-files).
   Check locals and applicable `use` aliases. Search outward for the
   first component, then follow the chosen path. Honor `@` from the root.
   A namespace can have a file, a directory or both. Consult child names
   even when there is no file. Include the prelude, enum constructors,
   declaration collisions and implicit dependencies. A call may need a
   signature and its type aliases to interpret an omitted constructor.
3. Parse each consulted file in full and make its declarations available
   before following bodies. Retain syntax for cross-file queries during
   preparation. Follow actual source edges, including `sourceof` and
   named children. Preserve comment ownership, canonical full names,
   unresolved spellings, recursive groups, ordering and asset identities.
   Only reached definitions enter a function's records. Selecting a
   namespace for publication still includes its members.
4. Share parsed files, lookups and completed groups among roots at the
   same revision. A failed root cannot poison an independent one. Bound
   live work by the supplied resources. Split large batches and release
   temporary state between groups if necessary. Report a limit on the
   work that failed. Existing object, transfer and language limits still
   apply where those representations are used.

**A lookup can depend on absence.** If `physics.speed` in `games.pong`
finds `games.physics.speed`, adding `games/pong/physics.g` can change
the answer without changing the caller. If the new namespace lacks
`speed`, report the missing member. Start resolution afresh on a new
revision. A file hash alone cannot key a bound result. Keep reusable
immutable programs under their existing identities. Start without a
persistent declaration index, invalidation graph or serialized syntax.

#### Reading from a pinned folder

**Design, tried in a [prototype](measurements/pinned-namespace-reads-guesses.md).**
The preparer returns an ordered list of namespaces. Each wants its folder
listed, its file read, or both. Its caller has a read-only session on the
source folder of one revision. It supplies them in order, a folder before
its file, and calls again.
The compiler makes no filesystem call, and the filesystem knows no G.

| In the folder | What the caller says |
|---|---|
| A folder with a G file below it, on a path that a G name can spell, or with an alias there | A namespace |
| Any other folder | Nothing. It takes no name from an outer namespace |
| An alias named like a G file | A file. Reading it answers `Invalid` or `Denied` |
| An alias with another name | A namespace. Listing it answers `Invalid` or `Denied` |
| A name that two branches made | A file or a namespace under the plain name. Asking for it answers `Conflict` |
| An asset that a constant names | List every folder on the way first. Each listing shows the contested names in it |

List a file's own folder before declaring its definitions, as a
definition cannot have the name of a namespace (`E028`). Give the preparer
the names in a folder only once the whole listing has been read. The
prototype gives them a page at a time. After a folder that fails on its second
page, a later root given to the same preparer could ask for it forever. Only a
name that no listing has is absent.

**Only the first namespace on the list is certain.** Every status but `Ok`
on its folder, its file or an asset that the file names stops the root,
`Missing` included. The others are guesses. The preparer looks for them after
a first unknown name, and the program may consult none of them.

| A guess | What the caller does |
|---|---|
| Its folder cannot be listed | Leaves out the folder, and the file if it is wanted too |
| Its file, or an asset that the file names, cannot be read | Leaves out the file |
| The program needs it after all | Nothing. The preparer puts it first on a later list |
| The program finds no room, as the source read so far fills the preparer's tables | Starts once more with a new preparer and reads no file on a guess. It still lists folders |

A failed guess is no error, since that would refuse valid programs. It is no
empty file or folder either, since that would hide the failure from a program
that needs it.

Whoever holds the project's root lists the folders above the source folder
before narrowing to it. The narrowed session cannot see that two branches
made the source folder itself.

The prototype looks below each folder of a listing to tell the first two
rows apart. It visits everything in a folder that has no G file, on every
preparation, and a failure there stops programs that never consult the
folder. In production the preparer should ask only about a folder that a
lookup or a declaration reaches, and take no for an answer. This is not built.

**Failure scope for a requested root**

| Condition | Result |
|---|---|
| Syntax error in an unconsulted file | Does not block this root |
| Syntax or declaration error in a consulted file | Report it even if the offending definition is unused |
| Type error confined to an unused body in a consulted file | Does not block this root |
| Invalid reached definition or missing required asset | Fail this root with its diagnostic |

This changes which errors block a named run. Keep whole-project checks,
reference searches and structural review explicit. They may visit every
file. A successful run makes no claim about unvisited files. Preparation
alone still cannot authorize execution. Keep graph import, stored binding
verification and the program's type and ownership checks intact. See the
[three comparisons](source_plan.md#measuring-namespace-loading).

## From Clicker to an executable

In a disposable instance, `garden src hash main tests.clicker.main`
gave program code hash
`bef3a610b5e52bd6e46b6956b1057fe8a8e764f139e012f6853ad3a086eb1224`
(P) and retrievable source root
`f51700870f0b5a5b26f64f69c78e942ad2099bc73dd894be691adafc63a7a72b`.
The ref-qualified SDK build produced 75,288 bytes with plain SHA-256
`85ee31d782aa5252fc8a3d39f45fee3a2db6a335ff1be5359ceb2132ff473ce9`
(B). In that explicit upload, PUSH copied and hashed those bytes and
`object_for(B)` rehashed the private executable on fill. Starting B as
a compositor client drew Clicker's first frame and exited 0.
[Finding programs](source.md#11-finding-programs) · [Init cache](../apps/init.c)

1. **Select the toolchain.** The active ID is
   `T = SHA256("garden-g2-v3" || S || C)` (ASCII tag, no NUL, two 32-byte
   digests of the manifest's Source binary and compiler). S embeds the
   native object bundle, target descriptor and bootstrap runtime, so it
   covers every input that Source gives a job. A different front end,
   compiler, support object or target selects another cache key. Init
   computes T and gives it to Source once the bytes of both are checked.
   A code start requires an established T.
2. **Hit.** Init looks up `i || P || T` in its private cache. A new,
   versioned entry holds B, the required Bedrock digest (or zero),
   direct statically known start edges, the binary length and an
   authentication tag. Init checks the tag against the lookup key and
   its own instance key. The executable bytes live separately in the
   content-addressed store under B. On a fill, init recomputes B on the
   very object to be executed. With A8g's trailer, also check its P
   against the key. On a match with a compatible Bedrock,
   use the existing start and wiring path. An already verified object
   may be reused. An unauthenticated binding is a miss. If the private
   fill fails its digest or trailer check, discard that fill and delete
   the corrupt row under the full 65-byte `i || P || T` key, even if P
   is pinned. Keep the pin and other toolchains' rows. Return corruption
   for this start. The next start misses and can rebuild the pinned
   program. If deletion fails, report the store error and keep the
   candidate out of use.
3. **Miss.** The source cell resolves the requested P against a retained
   graph snapshot. A hash-only request checks what the last preview selected,
   then installed and on-demand closures, main, live edit sessions and
   historical commits. In a tree it hashes every `main` first, then the other
   functions until one matches. Source remembers in memory which definition
   each of those `main`s and the program it found was, up to 1,024 programs. A
   later request for one of them loads and checks only what that definition
   reaches, without a search. An entry is two hashes of contents, so no edit
   makes it wrong. If the definition has been collected or can't be read, Source
   searches. A program that has the hash but fails its checks ends the lookup
   with their diagnostic. Init gives Source an absolute deadline of the build budget plus 30 seconds.
   Source reserves the job budget and a one-second reply allowance.
   An expired lookup releases its graph readers and leaves the port available.
   Recompute P before
   emission and retain the snapshot through completion. Source returns
   the checked program's direct start hashes alongside the successful
   result. It computes B from the checked bytes. Init copies into private memory,
   independently checks B and validates the matching P, T, dependency
   count and total entry size before tagging and publishing the complete
   entry in one KV transaction. The same verified-object start path
   serves the pending label. Derive code edges from the compiler and
   resolve them at the parent's T for collection. Keep content-hash
   edges as such.
4. **Failure.** Missing source, an omitted compiler, a checker
   diagnostic, compiler failure, oversize output, bad digest or full
   cache returns P and the reason to the waiting starter. A backend
   error after successful checking is reported as a compiler/toolchain
   fault. Release the build slot and partial state. Only successful
   results can publish or launch. A retry checks the cache afresh.

**Scope of the installation key.** Keep authenticated persistent hits.
The key authenticates two separate statements. A build row records which
compiler result was accepted, for reuse and collection. A slot's
[approval](store.md#the-boot-space) records which whole selection init
prepared or the owner chose, and [admits its services](system.md#approving-a-system-on-one-instance)
without reading a row. Keep every row check below for as long as its
[reader remains](source_plan.md#making-build-results-disposable).

**Verifying a persisted build.** A writer that moves a whole value
from (P, old T) to (P, current T) preserves both its B and its program
trailer. Init therefore stores an HMAC-SHA-256 over a fixed domain tag,
the 65-byte lookup key and the canonical versioned metadata (including B,
binary size, Bedrock requirement and counted, typed start edges).
Init computes it only for a checked build result. On a cold fill it
recomputes the tag using the *requested* P and T, validates B on the
private copy, and rejects a mismatch before using the bytes or edges.
Collection authenticates edges before marking children as well.

Persistent hits require a trust anchor outside the cached store.
The trusted runner generates 32 random bytes. For a persistent profile's
`disk.img`, it syncs an owner-only temporary file and links it into place
as `build-cache.key`. Concurrent first boots read the same complete key. Incognito,
other disks and profiles exposed by the guest share get a volatile key.
An unverified boot never receives this port. Bedrock reads the key and
grants it to the [verified init](#verified-installations). The key stays in
init's transient RAM. It is independent of the account credentials. A changed profile key makes
earlier bindings miss.
This permits a warm or persistent hit without trusting a claim of B
read from the same mutable cache value.

Ordinary PUSH populates the 33-byte content key `i || B`. A
[host-linked pair](running.md#replace-one-cells-runtime) has two such
entries, the app B and its runtime R. Changing R changes the digest in
the app header and therefore B, while P stays the same. Collection
follows B to R from direct pins, boot slots and the executables reached
through authenticated build rows. Starting B by byte hash works offline
without resolving P or choosing a toolchain. [Store contract](store.md#the-binary-cache)

## Selecting a runtime

`garden run` and `garden_run` send a checked START with `SOURCE_LINK`.
Source holds one graph snapshot from name resolution through cache lookup
and compilation. With `SOURCE_BUILD_PINNED`, it reads the verified entry
name from the installed or on-demand closure at the supplied source hash.
An empty runtime field selects the usual (P, T) cache binding, shared with
explicit builds. Init returns only B on a hit. On a miss Source returns B
after init acknowledges admission. Both paths require the declared Bedrock
digest to match before returning B for launch. Explicit export can still
target another Bedrock. The gateway starts B under the requested
label before another request can collect it. For a default link the
gateway marks this private start so init can authenticate the row for
the exact B and prepare its declared children. A direct byte start
continues to work without consulting the compiler.

[Edit and build in Garden](running.md#edit-and-build-in-garden) uses
a runtime BUILD followed by a START with a link request. The gateway
performs the link and the start in the same turn. Only the hashes of
the resulting artifacts cross the agent port.

```mermaid
sequenceDiagram
  participant C as garden
  participant G as Gateway
  participant S as Source
  participant I as Init
  participant W as Guest compiler
  opt Use a different runtime
  C->>G: src runtime trial
  G->>S: Build runtime at trial
  S->>W: Three sys.runtime roots and source records
  W-->>S: Packed descriptor and one page or less of code
  S->>I: Store by byte hash R
  S-->>G: R
  G-->>C: R
  end
  C->>G: START program at edit, optional R
  G->>S: Resolve and link at one snapshot
  S->>I: Checked program P, optional R
  alt Hit
    I-->>S: Verified app hash B
  else Miss
    I-->>S: Cache miss or three checked addresses for R
    S->>W: App snapshot and any selected runtime addresses
    W-->>S: Linked app
    S->>I: Store B and authenticate the binding
  end
  S-->>G: B
  G-->>C: B
  G->>I: START B at edit
  I-->>G: Cell and incarnation after wiring and pinning
  G-->>C: STARTED and DONE
```

The runtime build checks the three signatures together. Read-only inputs
are borrowed `str` values and destinations are `view byte`. The wrappers
supply the byte counts and return the destination for memcpy and memset.
Bounds checks trap locally. The [runtime compiler](../src/sys/compiler/ssa/source.g)
accepts only its restricted set of operations. It cannot generate
recursive calls through implicit memory helpers. The descriptor precedes
the entry points. Only the code is mapped.

For a selected app, init reads R through the frozen binary path and
checks its ISA, export names and instruction addresses. Both sides derive
`T' = SHA256("garden-link-v1" || T || R)` with no terminating zero.
A miss links ordinary direct calls. Only the three verified addresses
and the runtime digest enter the native link. Source verifies
the resulting header before init authenticates the row under (P, T').
Default builds continue to use (P, T). P stays independent of R.
The gateway starts by B before serving another request, including
collection. The label pins that exact pair even if the compiled row is
later collected. The ordinary start checks still apply.

## Where A8g and G2 meet

[Bare starts](running.md#bare-starts) carry a selection per root. Bedrock
checks the digest of each loaded file, validates program trailers and uses
the managed selection rules for direct masks, duplicate identities and
reachability. A raw native caller without a trailer can hold a scope but
cannot itself be called by program hash. For a line with init, restarting
the exact same frozen boot Memory at the same length retains its selection.
Each child starts with only its own reachable rows. The argument type,
namespace bindings, name and requested attachment rights are still checked
at [admission](source.md#11-finding-programs).

**Managed spawn.** G evaluates the target and argument once and tries
`CELL_SPAWN`. A selected caller can start only a reachable entry by P.
Absence is final. [Explicit preparation](system.md#preparing-and-starting-software)
obtains additional software before admission.

When a development start names P and its authenticated row has direct
requirements, init prepares the whole selection before replacing the
running label. For example, starting `tests.prog_spawn.main` also prepares
the reader and writer. The parent's first spawn can then use the writer
even when the parent decoded its identity from bytes. A display client
keeps the same selection across a desktop restart. Starting raw bytes by
their digest does not authorize a search for other programs.

**Explicit preparation.** In a verified installation, init
offers the gateway a separate send-only Channel in the optional
`tx` slot of its Source grant. The gateway can give this writer to
a launcher without giving it any of the management or Source ports.
The last writer closes the service. An installation can omit it.

A caller uses [sys.prepare.ask](../src/sys/prepare.g) with the entry's
source identity H and the bound declaration D of its named parameter.
Send those two 32-byte hashes and one dedicated reply writer. Source
checks the installed or on-demand pin and D, which includes the full
name. The live pin supplies the code hash P and structural boot type.
These facts are rebuilt on first use after restart and discarded on drop.

```mermaid
sequenceDiagram
    participant L as Launcher
    participant I as Init
    participant S as Source
    participant B as Bedrock
    L->>I: H, D and a fresh reply writer
    I->>S: Check pin and declaration
    S-->>I: P and boot type
    loop Authenticated direct dependencies
        opt Missing result
            I->>S: Build this P under H and the active toolchain
            S-->>I: Checked result with direct edges
        end
        I->>B: PROGRAM_IMAGE for exact B
    end
    I->>S: Recheck H and D
    I->>B: PROGRAM_SELECT with held Images, indexes and entry key
    I-->>L: H, status and optional owned Program
    L->>B: Borrow Program and supply fresh argument grants
```

A miss stays inside H. The checker already computed the hashes of
named program targets there. Consecutive misses can reuse its verified
model while it fits alongside the compiler input. A displaced model costs
another read of H. A hit still has to authenticate each binding.

Init checks the current pin and entry key after building, then acquires
the exact selection before dropping temporary Images. The reply echoes H
and carries a signed eight-byte status and one optional Program slot.
Success moves one attachment with READ and TRANSFER. A missing pin or
mismatched declaration returns a negative status with no attachment.
Abandoning the private reader releases a queued result or prevents
delivery. A build already underway may finish. The caller must trust the
service, keep H for source display and recheck its choice before granting
access. Admission checks the structural argument and borrows the handle.
A [held](store.md#saved-programs) choice opens from its record, and init
asks neither Source nor the compiler. The same Channel makes a hold and
answers whether one is complete.

**Temporary legacy path.** An unselected caller can use a boot entry.
On a bare miss there it waits on a private `PROGRAM_RESOLVE` reply. The
request must name `SYS_OBJ_PROGRAM` as its result kind. Bedrock refuses
a status-only request before allocating a reply endpoint. Siblings keep
running. Code from the C backend asks after `SYS_E_NO_PROGRAM` and
rebuilds the message from the saved value. Native code asks before each
start by identity. It copies the value before the wait and moves the
attachments after it. Both drop the offered end on final refusal.

Init authenticates each (P, T) row and builds missing programs with
Source. It uses the [staging work list](../apps/init_build.h) to map
direct edges to indexes. For each exact B, `PROGRAM_IMAGE` returns a live
Image or asks init to supply frozen bytes and assets. On a miss Bedrock
checks the digest, executable and resource layout and takes its own hold
on the pool object. Init releases the pool slot when it has no other user.
An export of the same binary counts as one while its client reads. The slot
then stays taken until the Image goes.
`PROGRAM_SELECT` checks the root key including the boot type and returns
a [prepared entry](system.md#executable-lifetime). Init drops the temporary
Images and moves the Program into the reply. G passes it as the child's
`binary` and drops it after the attempt. Remove the retry, private reply
and runtime wait with the [last legacy caller](source_plan.md#retiring-the-executable-catalog).

**Transferring an entry.** A Program has READ and TRANSFER. Move it over
an ordinary Channel or in a startup argument. The sender can strip
TRANSFER to prevent forwarding. There is no DUPLICATE. A queued message
owns the reference until delivery or discard. Starting borrows the handle.
Pass the handle in `binary`, leave `key.code` zero and supply the expected
structural boot type in `key.boot`. Bedrock reads the entry directly.
A second identity or a type mismatch fails before admission. The same
handle cannot move in the argument. A refusal leaves all handles with the caller.
On success the child acquires the entry and takes the argument under
the caller's share and name chain. The preparation service never needs
the argument grants.

**Independent admission.** A starter with Instance WRITE can also borrow
a Program as the root's `binary`. Supply the structural boot type and
leave code, size, assets, native boot endpoint and runtime override zero.
The entry supplies the exact executable and its bindings. The Image keeps
its charge. The root gets its own share, label, heap, default store and
descendant key. CHECK acquires no entry. A successful start takes its own
hold so the starter may drop the Program immediately. The existing
Memory path still accepts explicit binary and asset inputs.

**C content edges in a source slot.** A checked `binary` expression
contributes a BUILD_CONTENT edge at the same point as a `prog` reference
contributes BUILD_CODE. Both enter the authenticated row. Init admits
the local Source digest, using the private image it verified before
granting the installation. A pushed artifact alone cannot qualify. The slot
pins the content hash directly. The G root can [request that service](source.md#8-init-and-the-root-function)
on a later boot. That grant requires fresh verification on that
boot. A content Image in the managed selection carries no startup
interface. Only a G entry with a verified trailer can start a child.

**Limits.** A managed selection can name 64 entries, one per bit in a
direct index mask. Each executable including its trailer or content
object fits in 4 MiB. The cache and direct starts can handle larger images.
The bare boot line still enrolls up to eight targets. Installed roots
use charged Images and Programs. Separate selections can choose
different B for one P.

Init's READ handle pins the frozen image while its task is stopped.
Bedrock checks the interface and lengths under the lock, then releases it
to hash a new Image.
It checks ownership again before installing assets or exposing the entry.
A managed hit reuses the live Image without hashing or releasing the lock.

```mermaid
flowchart LR
  A[Check init and frozen image] -->|Pinned bytes| B[Hash and compare outside lock]
  B -->|Reacquire lock| C[Recheck owner and capacity]
  C --> D[Install Image]
```

**Explicit source build.** `garden src build tests.hello.main` resolves
the name at `main` and holds that graph snapshot through the reply. An
optional final argument selects another ref, session or commit. The source
cell verifies the binary's SHA-256. The CLI writes the bytes atomically
and prints the path. On failure it writes the diagnostic to stderr and
returns a nonzero status. Source computes the program hash and looks it up in
init’s authenticated cache before starting a compiler cell. A hit returns checked bytes.
On a miss, init admits the checked result by the same path as a start, and
acknowledges the committed row before Source returns bytes to the caller.

```mermaid
sequenceDiagram
  participant CLI as garden src build
  participant S as Source
  participant I as Init and local cache
  participant W as Guest compiler
  CLI->>S: Name and revision
  S->>I: Program hash from selected snapshot
  alt Cached
    I-->>S: Read-only verified binary
  else Miss
    I-->>S: Compile
    S->>W: Frozen records and link inputs
    W-->>S: Read-only flat binary
    S->>I: Checked metadata and bytes
    I-->>S: Cache commit acknowledged
  end
  S-->>CLI: Binary bytes
```

## Executables with blob constants

Both build paths use the order printed by `lang assets`. Each distinct Blob
ID the program reaches contributes a 32-byte slot, `struct sys_asset_slot`,
in bytewise order of the ids. Init, Bedrock and the Mac CLI read
ids out of that order as no manifest. The 16-byte footer contains the eight-byte
magic `GRNAS02\0`, the 32-bit slot count (1–60) and a zero reserved word.
The executable records no length and no path. The section immediately
precedes the optional named-program trailer. Bit 1 in the binary flags,
`SYS_BINARY_ASSETS`, requires the section.

Source checks the hash B of the complete compiler reply and
verifies its manifest against the live checker before returning the binary.
Building by source hash checks the exact local program closure pinned by Add or an on-demand run.
For a local installation, Source checks each reachable blob in the
public catalog or the filesystem's public blobs. For a shared installation,
Source reconstructs the closure and
matches its blob inventory. The filesystem verifies and retains every
required public blob before Source commits the program pin. For a range installed
in the image, Source checks its catalog declaration at installation.
An Add budgets 90 seconds for its blob checks. Failed attempts preserve
existing installations. [Source sharing protocol](source-pack.md)

Init can satisfy an entire manifest from the verified image catalog.
The catalog, `/system-assets`, holds the eight-byte magic `GRNSYS3\0` and a
u64 entry count, then a u64 length and a 32-byte Blob ID for each entry,
then the entries’ data in order. Integers are little-endian. A clear high
length bit selects a complete v1 payload. A set high bit selects a 64-byte
v2 descriptor and the other bits give the final payload length. At boot,
init checks each Blob ID, descriptor form and length. The image builder
takes complete payloads from `SYSTEM_ASSETS` and up to eight installed
descriptors from `tools/system-ranges.txt`, one hex descriptor per line.

For [source slots](store.md#the-boot-space), staging builds the
same catalog from the distinct IDs in the verified manifests, in first
encounter order. Live staging reuses verified entries from the current
build. An ID in neither catalog must name a complete local
public v1 blob that fits a single filesystem `SHARE_MAP` (2 MiB). Init
checks each copied body against its ID before storing the frozen bytes.
An installed range retains its declaration only. Bootstrap access to
such a range still yields an empty slice. At most 60 distinct IDs fit.
Both first cells can open this selection offline. A font used by the
root and child appears once on disk. A blob used only by the child
is bound only to that Image. Unreachable constants need no payload.

Programs with only complete image payloads share the image's frozen Memory.
If the image lacks coverage, init can copy the program's entries from
the retained catalog. Image preparation and direct Memory starts each need
a sole holder for private tables. Otherwise init makes a blob table: one frozen page of Memory holding the
eight-byte magic `GRNBLT1\0` and a u64 slot count, then for each slot in
slot order an i64 record size and a u64 object index. For an untagged
index and a nonzero record size, the size is the signed value from the
filesystem's complete local grant and the index names the record's Space.
A slot with record size zero is in the image's catalog, which
the index names, or with index `UINT64_MAX` a blob of no bytes. Init binds
each Space, catalog or pager to the table with `SYS_OP_ASSETS_BIND` as it has
it, while it writes the table, and drops its own handle, so that it holds
one grant at a time. On an ordinary launch, bit 63 of a nonempty object
index marks a pager bound to the slot's v2 range ID. The low bits select
the endpoint and the record word holds the authenticated byte length.
The runtime reserves the range at startup and submits `ASSET_PAGE` through
the fault slot on a read. When bit 62 is also set, the endpoint serves an
installed range. At the first use of the constant, the runtime requests
offset zero and binds the range and its first verified Space together.
An unavailable first chunk leaves that cell’s slice empty.
A managed Image can mix an installed range with a retained local
payload. In that case init binds a frozen copy of the manifest's
catalog as object zero alongside its scoped pager channels. Only
init can bind private Memory. It must own and fund the sole handle
with READ and DELEGATE, with no writers or nested bindings. The
reader gets only READ. Without filesystem service, and for its bootstrap dependencies,
these particular declarations yield empty slices. [Remote paging](file_system.md#first-touch-of-a-public-range)
A table has at most 60 objects. Init then freezes
the table, and Bedrock holds the objects while the table lives.
Building a blob table needs no read of a store blob by init.
[Who vouches for the bytes](file_system.md#blob-constants-in-g)
Bedrock checks only
that the Memory is the image's catalog or frozen, and at least as large as
a table of the program's slots. The cell's
runtime tells a table from the catalog by its magic. It opens a bound catalog or Space with `SYS_OP_ASSET_OPEN`, maps the catalog at the start and a
Space's record at the cell's first use of that slot, and finds a catalog
slot by its id. A malformed table or a missing slot ends the cell with
`SYS_E_BOUNDS`, a writable mapping with `SYS_E_RIGHTS`, and a record that
cannot be mapped with the error of the map, at that first use.
Ordinary function spawns
inherit their executable's blob Memory. A direct start moves the table's
allocation charge from init to the target slot after
admission. A catalog entry charges its single shared allocation to the
Instance caller that enrolled it. The image's catalog is charged to no slot. Ordinary capability moves retain their
original accounting. When an entry is unavailable, its named spawn returns
that entry’s admission error. Init retries catalog allocations before each boot-line
program. Once the filesystem is running, init tries each entry with a blob outside the image's catalog once during boot.
Gateway starts and filesystem recovery retry pending entries. Gateway controls
can be served while a recovery lookup waits for the filesystem. If an ordinary
boot-line program lacks its blobs, init records a failing exit status
and continues to start the other programs. G installs every slice before
evaluating globals, a store blob's to be mapped at its first use. An
image without blob slots skips the exchange entirely.
[Filesystem launch sequence](file_system.md#blob-constants-in-g) · [Run the fixture](running.md#programs-with-blob-constants)
