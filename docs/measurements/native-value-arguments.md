# 2026-12-20, native fixed value arguments, object text bytes

A fixed value passed last needs its own storage even when no later
argument can change it. The callee can still write to the original
through a global or a view. Capturing the value increased Home's
native object text by 20,464 bytes (1.14%).

| Program | Before (B) | After (B) | Added (B) |
|---|---:|---:|---:|
| sys.home.main | 1,790,813 | 1,811,277 | 20,464 |
| sys.home.drawings.main | 1,931,103 | 1,953,631 | 22,528 |
| sys.home.frame.main | 1,136,756 | 1,149,180 | 12,424 |
| sys.compositor.main | 714,975 | 722,343 | 7,368 |
| sketch.main | 291,826 | 292,910 | 1,084 |
| tests.compiler.scan.main | 1,043,160 | 1,054,172 | 11,012 |

Of the 294 roots in `tests/compiler/suite.py`'s `programs()`, 129
produced identical checked input. For the other 165 pairs the median
increase was 788 bytes, range 0 to 22,528. Six had unchanged text size.
The sum of the increases was 397,408 bytes. This counts common functions
once per program. Executable object sections include literal bytes and
precede flat linking. Installed footprint, peak memory, compile time
and runtime cost are separate measurements.

## Procedure

Apple M5 Max, macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB
guest pages, ordinary EL0 without nesting. Use the Mac target and
the source tree at `419d830df` for both exports. In the second build
change `direct` in `tests/compiler/export.c` to request a snapshot for
every ordinary call argument, keeping the existing decision for
spawns. For each root run both exporters with `--program src` and
the same qualified name. Skip identical streams. In one batch pass
each changed pair, control first, through `program.programs` in
`tests/compiler/program.py` (mode 9). Sum the sizes of ELF sections
with SHF_EXECINSTR in each returned object. One comparison per root,
all pairs completed.

Any later copy elimination needs to preserve the value even when
the original is writable through another argument, a global or a
view passed on by the callee. The alias cases in
[build_fixed.g](../../lang/test/build_fixed.g) exercise the distinction.
