# Capability table in G (C0)

The G cell matched the C harness on all 4,096 operation results and all
four A1 seed hashes. The [measurement entry](../measurements/sv-c0-cap-pair.md)
records six alternating pairs of boots. The G timer covers local table
and object operations. The C timer includes a ring submission for each
operation and one doorbell per 500 clone/drop pairs.

CBMC 6.11.0 checked the emitted C for one clone or move, followed on
success by lookup and drop. All four cases passed for every rights-mask
byte, including same-table moves and a destination at generation wrap.
A broader check of one arbitrary four-byte operation from a populated
fixture reached its 120 CPU-second limit without a verdict.

The hand translation covered all nine G table functions. Lean 4.36.0
checked rights and slot counts on that model.
For a successful clone or move, the child’s rights are a subset of the
source’s. A clone adds one slot for its object and uses one free slot.
A move preserves every object’s slot count and the total free count,
including when both handles belong to the same table. These proofs cover
tables of 384 slots. Counts for queued capabilities, free-list integrity
across restart and growth, general trap freedom and equivalence with
the emitted C remain open.

**Implication for C1.** A move installs its child before removing its
source. When both indices refer to the same table, removal must read the
table produced by installation. A Lean emitter for this subset can return
the updated array for the whole borrowed view and represent a trap
separately from an operation’s normal refusal. The other constructs needed
here were records, fixed arrays, checked arithmetic and indexing, early
returns and bounded loops. Links, retargeting references, growable
buffers and coroutines fell outside the table subset. If a port is
approved, this subset gives C1 a first target.

**Reproduction.** The runnable cells, CBMC harness and pinned Lean model were
part of [historical PR 363](https://playbit.garden/historical/pr363.md).
The trial closed without merging. These commands require a checkout of the
original experiment at `4e7221f04e270b92002503a09aba0cb4f3e68591`.

```sh
gmake
sv/test/c0/compare.sh
```

For the optional proof and bounded checks, run `sv/spec/c0/prove.sh` and
`sv/test/c0/cbmc.sh table` in that checkout. Its `docs/sv-c0.md` gives
the four hashes, checker assumptions and time-limited command.
