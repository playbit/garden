# 2026-11-08, lang A6d, zero-default named construction and constants

The two forms the second app asked for (docs/lang_plan.md A6d): a named
construction whose unnamed fields are zero, and `const`, folded by the
compiler; `apps/clicker.g` rewritten with both, the protocol's numbers
under cell/scene.h's names and every node built by naming the fields
that matter. Nothing under `cell/` or `sv/` changed and nothing on a hot
path moved: the emitted C of the unchanged clicker was byte for byte the
same before the app was touched, so no timing. The usual machine: Apple
M5 Max, macOS 27.2, the Garden image under Virtualization.framework with
nested virtualization, 4 KiB pages, the memory display; `./run.sh
compositor=0 input=apps/clicker.input frames=250
_build/apps/compositor.bin _build/apps/clicker.g.bin`, one boot before
the change and two after.

| Measure | Before | After |
|---|---|---|
| `apps/clicker.g`, the file | 319 lines, 14,795 bytes | 360 lines, 16,410 bytes |
| the program, without the glyph table (`fn atlas`, 97 lines, 6,764 bytes, unchanged) | 222 lines, 8,031 bytes | 263 lines, 9,646 bytes, of which the 35 constants are 970 bytes |
| `rect`'s node | `Node { u32 (10 + i), 0, 2, 0, i32 (40 + i % 4 * 160), i32 (60 + i / 4 * 120), 120, 80, (if on[i] then 0xFF40C080 else 0xFF505860), 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, fix 32 byte }` | `Node { id = FIRST_RECT + u32 i, kind = NODE_RECT, x = i32 (40 + i % 4 * 160), y = i32 (60 + i / 4 * 120), w = 120, h = 80, color = (if on[i] then ON else OFF), flags = NODE_INPUT }` |
| the transcript: 14 pointer and 2 key messages and the summary line | | the same lines word for word on both boots; a message's `t` is the script's time plus the boot's start of `sv` (346 and 354 ms), as before |
| the font resource | `45c95ab2b1a3d2f4` | `45c95ab2b1a3d2f4` |
| frame 200 | `dc8f576116b3719d` | `dc8f576116b3719d` on both boots |
| the nine states the frames pass through | | the same nine hashes in the same order on both boots; 14 and 4 of 242 frames differ from the boot before by a state beginning a frame earlier or later, as A6c measured between boots |
| exits, `sv`'s count of the cell's doorbells | 674 | 674 on both boots |
| the image, `apps/clicker.g.bin` | 120,296 bytes | 120,200 bytes |
| `lang/test.sh` | 148 passed | 157 passed: `build_zero.g`, `err_zero.g`, `build_const.g`, `err_const.g`, `err_keyword.g`, the doc examples |

The program grew by the 35 lines that name the protocol, which the C
clicker takes from cell/scene.h, and by a statement that passed 100
columns once a literal became a name; each construction is about as long
as before, since a field's name stands where a zero stood, and says what
each number is. The exit count was the one number that moved on the way:
a first draft began every `print` with the string constant `CLICKER` in
place of the literal's first nine bytes, and `print` writes each
argument with a `WRITE` of its own, so the 16 message lines cost 16 more
doorbells (690); the constant stays where the prefix was an argument
already, the summary line, and the two message prints keep their one
literal each.
