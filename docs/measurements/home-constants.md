# 2026-12-26, checked constants in Home, edit cost and size

[Home M12–13](../home.md#trying-g-constants-in-home) ·
[A9](../lang_plan.md#reading-checked-constants-as-data) ·
[Reproduce](../../tools/home-constants/README.md)

**Clock — keep text.** Writing `-8 * 60` explains a number, but changing
it with the clock controls now requires deciding what to do with the
expression. There is still just one setting. Reconsider if people need
several related time settings they can usefully edit together, and the
checker and editing support are already paid for.

**Appearance — keep text for the desktop and themes.** A linked highlight
is useful. Change one color, see both consequences and keep that rule for
the next edit. That saves a second edit each time. It does not justify the
cost of this implementation for seven colors. Revisit authoring or importing
linked themes if people repeatedly maintain such relationships and a shared
reader can offer precise errors and direct navigation cheaply. A desktop
can still take a reviewed copy of the seven values.

## What a person does

| Starting with the document open | Today's text | G trial |
|---|---|---|
| Change the offset by 15 minutes | One press, saved | Same for a literal. With `-8 * 60`, press **+15 m** then **Replace expression with UTC-07:45**, or edit the source. |
| Make Accent and Highlight yellow in Evening | Select and enter `#FFD400` twice, then Save | From Highlight choose **Follow ACCENT**, enter it once, then Save. Starting at Accent needs no follow step. |
| Change Highlight alone | Edit the field and Save | Choose **Replace with literal**, edit the field and Save. Later Accent edits leave it alone. |
| Try the result, then use it | Preview in the theme, then **Use on This Desktop** | Same. The trial writes seven literals, including defaults. Subsequent theme edits do not change the desktop. |

The picker test starts with just two definitions. Changing the second
from `42` to `0xFFD400` gives exactly these bytes, including the final LF.

```text
-- mine
const HIGHLIGHT u32 = ACCENT
const ACCENT u32 = 0xFFD400  -- keep
```

Replacing the reference changes only `ACCENT` on the second line to
`0xABCDEF`. Clock's retry similarly keeps the comment, spaces and final
LF around the number. The G writer replaces a checked initializer span
and checks the resulting whole file again. Comments *inside* a replaced
expression go with it. Follow works for direct names. Other computations
require editing the source or replacing them. Edit as Text opens the
file without jumping to the initializer. The trial blocks applying or
pasting over existing destination expressions.

## Reading and repairing

The [private adapter](../../tools/home-constants/checked.g) uses the
compiler lexer and parser, checks the entire standalone input in Whole
mode, then reads type kinds and folded sign and magnitude from the table.
It records declaration and initializer offsets into those bytes. It
rejects other declarations before extraction. The earlier #821 pilot
could show folding but skipped declarations and printed type spellings.

```mermaid
flowchart LR
    F["Evening at revision r"] -->|observed bytes| W["Whole checker"]
    W -->|"u32 values and ranges"| P["Home preview"]
    P -->|"edit ACCENT only"| C["Splice and recheck both colors"]
    C -->|"Save against r"| F
    P -->|"Use on This Desktop"| D["Validate and copy seven literals"]
```

- Both readers enforce −720 through 840 and reject missing Clock values,
  unknown names and duplicates. Text accepts `+840`. G rejects unary
  plus. The trial requires an `int` and allows just `HOURS` as a helper.
  It checks magnitude before converting to a signed offset.
- Missing colors take built-in values. Unknown keys fail. Each G color
  must be a `u32` and fit 24 bits. `0x1000000` fails in Home,
  `0x100000000` in the checker. Negative unsigned values, a cycle,
  an unresolved name, a function and division by zero in an unused
  constant all fail without returning a partial palette.
- With `?` for minutes the text page asks for a whole number on line 1.
  G says “Line 1 failed the G constant check.” With a broken Accent on
  line 3, text gives a color example. G shows line 3 and
  `E002 ACCENT:1 Lexical bad number "0x"`. The compiler's relative
  location competes with the page's line. Location recovery can fall
  back to line 1. Neither G message helps as much as the text one.
- Both keep the last usable state through a bad edit, observe a repair,
  and accept a retained revision republished as a new revision. A stale
  save preserves the draft and the newer file. Clock's explicit retry
  splices into the newer text. At restart with invalid files the first
  desktop uses UTC and built-in colors. The second retains +60 and its
  own window color. The two desktops here are separate page states and
  document cells on one filesystem. The UI run also restarts with valid
  files and checks the chosen values.

**The gray edits.** Start at window `0x1E1E1E`, text `0xF0F0F0`.
Anna sets text to `0x777777` (contrast 3.72). Ben independently sets
window to `0x777777` (3.93). The host Source control merges the separate
definitions and checks successfully at **1.00**, below Home's minimum 3.
Independent Accent and Desktop edits also combine. Editing the same
scalar twice or editing separate fields of a single PALETTE definition
conflicts. Home also requires 2 for titles against the desktop.

**Ordinary files.** On both paths Ben's newer revision wins against
Anna's stale draft. No definition merge occurs. The harness separately
publishes the combined bytes. Home refuses the whole palette, keeps
Ben's colors while running and leaves the bad bytes available for repair.

## Measured costs

Garden `9e0bc5035`, Apple M5 Max Mac17,7, macOS 27.2, 16 KiB host
pages. Local Virtualization.framework, Garden Linux 7.3.3, 4 KiB guest
pages, EL0 without nesting. Four vCPUs and 2 GiB for the observation
runs. The same Mac ran the UI at 1280 × 800. Text then G in one replay.
These are small samples under variable load. Ranges include outliers.

| Warm edit, median ms (min–max) | Text | G |
|---|---:|---:|
| Clock, external save reply to page state | 0.618 (0.487–0.756) | 1.817 (1.615–2.000) |
| Appearance, external save reply to page state | 0.840 (0.772–0.968) | 2.131 (2.006–2.272) |
| Clock, save shortcut to changed scene | 62.607 (58.121–77.286) | 84.478 (80.534–87.456) |
| Evening, save shortcut to changed scene | 69.767 (60.116–157.462) | 75.112 (71.456–85.120) |

[Observation](../../tools/home-constants/observe.g) uses 11 samples
after one warm-up, alternating winter and summer offsets or the base
and Anna palettes. The guest timer starts after the external writer's
SYNC reply. The observer may already be awake. It ends at adoption
before drawing. This uses a prebuilt checker worker.

[Scene](../../tools/home-constants/ui.py) uses six saves after one warm-up.
The host starts just before sending Command-S and polls for the changed
UTC or RGB label in Home's scene. Both alternate the same displayed
values. The theme text changes two literals, G changes one with a
dependent. This includes CLI and polling overhead, saving, observation
and scene updates. It excludes typing, first compilation and physical
display latency. Covered background windows stopped drawing during
setup. Those attempts are excluded. The complete runs use Garden's
windowless display. The spread precludes attributing the whole
difference to checking.

| Size in bytes, including final LF for files | Text | G |
|---|---:|---:|
| Clock, −480 | 22 | 32 literal or 35 expression |
| Seven colors | 117 | 194 literals or 192 linked |
| Home binary | 2,975,124 | 3,143,732 |
| Additional checker program in UI | 0 | 1,174,624 |
| Home plus checker | 2,975,124 | 4,318,356 |

The extra **1,343,232 bytes** cover both pages together. Unchanged
children, the compiler service and caches are outside this comparison.
Linking the check directly into Home hit E026 at 68 stacks against 64
(replace `checked.read text` by `checked.check text` in both trial
readers and check `sys.home.drawings.main`). The trial starts a worker
per check with at most 2,048 bytes, 16 definitions and a reply channel.
The guest builds that program from trusted sources. The document is
never compiled as a program. The separate host-built worker used for
observation is 1,054,460 bytes.

| Memory held by cell 0, MiB, one sample per state | Text | G |
|---|---:|---:|
| Isolated reader, Clock / palette | 3.0 / 3.0 | 35.0 / 35.0 |
| Home with Clock editor / Evening editor | 219.6 / 236.7 | 225.8 / 239.9 |
| Home during preview / after applying | 214.1 / 214.3 | 217.4 / 217.6 |

The diagnostic reader pauses with the text result or checked table live.
The Home rows sample the parent after the checker has exited, with
other UI allocations still present. These are `garden cells` charges.
They cannot be added or used as peak RSS. No estimate of a smaller
frontend, shared service or combined compatibility binary is included.

## What code goes away?

[Count](../../tools/home-constants/count.py) uses nonblank G lines
excluding whole-line comments. Parsing and domain tests share functions,
so the first column of costs includes both. The hex helpers are counted
once. The Clock space helper also serves today's palette parser.

| Function groups | Text | G trial |
|---|---:|---:|
| Clock read and validate / compose / publish | 42 / 17 / 9 | 17 / 18 / 16 |
| Appearance read and validate / compose / publish, duplicate and apply | 36 / 20 / 30 | 23 / 40 / 44 |
| Hex field and display / contrast predicate | 18 / 1 | 18 / 1 |
| Recompute dependencies and authorize replacement | 0 | 19 |
| Five affected Home files including controls | 1,844 | 1,942 |

The last row includes the preceding groups. Add 119 lines for the
adapter, 27 for dispatch after a frame and a net three in the private
compiler hook. A single pending edit per frame suffices for the scripted
actions. Rapid competing inputs were not tested.

The text format tests count 32 Clock and 52 Appearance lines. The G
experiment adds 50 lines of checks across both, 16 Clock and 66 picker
control lines, excluding embedded case bytes. Another 158 lines exercise
observation for both paths. The 57-line fixed stand-in tests the controls
only. All timings and screenshots use the actual readers. These counts
exclude host drivers and existing shared tests.

Only the G-only copy drops the two line scanners and their text syntax
errors. It still needs schema rules, range and contrast checks, byte
splicing, defaults, preview, observation, conflicts, restart and tests.
Keeping existing documents readable and editable preserves both text
readers, both writers and the 84 lines of format tests. **No production
reader or writer can be deleted under those conditions.** A separate
importer would still need to understand the old syntax. This experiment
does not measure a migration or change the stored contract.
