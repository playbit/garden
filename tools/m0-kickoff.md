You are implementing milestone M0 of a new operating system. The repository is
`~/playbit/garden` on this Mac (Apple M5). Nothing exists yet except the documents.

Read, in this order, before planning anything:
1. `~/playbit/garden/AGENTS.md`: how to work in this repo. It is normative.
2. `~/playbit/garden/docs/project.md`: all of it once, then section 4 (M0) again, slowly.
   Section 4 is the spec you are implementing.

Environment:
- You edit on the Mac. `cell/` and `apps/` build on macOS with a clang that
  has `lld` and the `aarch64-unknown-none-elf` target (Homebrew LLVM; Apple's
  Xcode clang has no `lld`). They also build inside the VM.
- `sv` builds and runs only inside the Lima VM named `os` (Ubuntu arm64, KVM
  through nested virtualization). From the repo directory run commands in it
  with `limactl shell os -- <command>`. `dev/lima-up.sh` starts it and
  verifies `/dev/kvm`. Never try to build or run `sv` on macOS.
- The VM kernel uses 4 KiB pages. Memslots are still 64 KiB aligned, per spec.

Task: implement M0 exactly as specified in docs/project.md section 4: `abi/abi.h`,
`sv/`, `cell/`, `tests/hello/`, `build.sh`, `docs/measurements.md`, meeting
all five acceptance criteria. Strict C11 and aarch64 assembly, freestanding,
no libc, no third-party code. AGENTS.md section 2.6 (Tiger Style) binds
`abi/`, `sv/` and `cell/`; `apps/` is exempt and written plainly.

You are in plan mode. Produce the plan and stop. The plan must contain:
- the file list, one line per file saying what it holds
- the memory map and ring layout you will encode in `abi/abi.h`, checked
  line by line against the spec
- the `sv` exit-handling table: `exit_reason` → action
- the cell boot sequence (stack, bss, vectors, translation tables, SCTLR)
  with the specific values you will write to TCR_EL1, MAIR_EL1, SCTLR_EL1
  and the table entry attributes, each with the Arm ARM field names
- `build.sh` structure: which target and flags each file compiles with, and
  what it does when run on macOS versus inside the VM
- the test sequence: build, run hello, fault test, both benchmarks, and what
  "pass" means for each
- anything in the spec you believe is wrong, contradictory or underspecified,
  with your proposed resolution. Do not silently deviate later.

After the plan is approved, implement in this order, keeping the tree
buildable at every step and committing after each step:
1. `abi/abi.h` and the `build.sh` skeleton
2. `cell/`: `_start`, vectors, MMU setup, `hcall`; `tests/hello` printing only
   the greeting
3. `sv/`: KVM setup and the exit loop; run hello end to end inside the VM
4. the deliberate-fault test (acceptance 3)
5. the two benchmarks and `docs/measurements.md` (acceptance 2 and 5)
Initialize git in `~/playbit/garden` if it is not a repository. Small commits
with plain messages. Do not push.

References, for reading only, never for copying:
- Solo5: `tenders/hvt/hvt_kvm_aarch64.c` and the aarch64 files under
  `bindings/hvt/` (KVM vCPU init, MMIO hypercalls, guest boot). Clone it to
  `/tmp`, not into the repo.
- The Linux KVM API document (`Documentation/virt/kvm/api.rst`) for ioctl
  semantics and the arm64 specifics of `KVM_ARM_VCPU_INIT`, `KVM_SET_ONE_REG`,
  `KVM_EXIT_MMIO`.
- The Arm Architecture Reference Manual for TCR_EL1, MAIR_EL1, SCTLR_EL1,
  VBAR_EL1 and the stage-1 descriptor format. Cite the register or section in
  a comment wherever you set one.

Stop and report instead of working around it if:
- `/dev/kvm` is missing in the VM, or `KVM_CREATE_VM` / `KVM_RUN` fails
- the synchronous round trip is more than 10× the order of magnitude the
  spec expects
- the spec is contradictory in a way your plan did not already resolve
- anything would require third-party code, a libc, or a build tool other than
  clang, lld and llvm-objcopy

When done, report: the measured numbers with machine, kernel, page size and
whether nested; which acceptance criteria passed and how you checked each;
every deviation from the spec; and the files that are high blast radius
(`abi/abi.h`, the memory map, the vector table, the MMU setup) for human
review, with links to the exact lines.
