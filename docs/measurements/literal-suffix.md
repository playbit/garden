# 2026-12-17, native literal ordering, identical trailing bytes

[Sharing native code](../shared-code.md#plan-after-n7) · Static layout study

Sorting distinct string payloads independently by increasing length,
then by byte value, gave **86,599 identical trailing bytes** across four
programs. A common end aligned to 4 KiB would contain 21 whole matching
pages. This counts payload bytes only. No executable was relinked and
no RAM saving was measured.

| Program | Distinct payload bytes | Input SHA-256 prefix |
|---|---:|---|
| Sketch | 111,429 | `4699cc557ca4` |
| Home | 135,381 | `11e049ab8757` |
| UI Gallery | 124,394 | `abc2bdfb6d3a` |
| UI Demo | 112,392 | `6dcc8f346f15` |

The [icon atlas](../../src/std/ui/icons.g) and [Unicode tables](../../src/std/text/unicode/data.g)
supply large literals. Adding a smaller string leaves the end of this
ordering intact. Adding a larger one can change every page boundary.
The model omits other pool contents, address fixups, alignment and
any cost of isolating a suffix inside the immutable prefix.

## Reproduce

From the [repository root at #450](https://github.com/playbit/garden/tree/1c73eed0ae6f153494628c4a1c91dc7bf1a2d22d),
export one checked input per program on Apple silicon. This is a host
calculation with a hypothetical 4 KiB mapping unit. The record numbers
belong to the [test exporter](../../tests/compiler/export.c).

```sh
set -eu
gmake _build/native/export
out=$(mktemp -d)
for app in sketch sys.home sys.ui_gallery tests.ui_demo; do
    _build/native/export --program src "$app.main" "$out/$app.in"
done
cd "$out"
python3 -B - <<'PY'
from pathlib import Path
from struct import unpack_from
from hashlib import sha256
from os.path import commonprefix

pools = []
for app in ("sketch", "sys.home", "sys.ui_gallery", "tests.ui_demo"):
    data = Path(f"{app}.in").read_bytes()
    literals = set()
    for i in range(8, len(data), 16):
        op, n = unpack_from("<H6xQ", data, i)
        if op == 35 and n:  # STRING followed by CHUNK records
            chunks = range(i + 16, i + 16 + 16 * ((n + 7) // 8), 16)
            assert all(unpack_from("<H", data, j)[0] == 36 for j in chunks)
            literals.add(b"".join(data[j+8:j+16] for j in chunks)[:n])
    pools.append(b"".join(sorted(literals, key=lambda s: (len(s), s))))
    print(app, len(pools[-1]), sha256(data).hexdigest()[:12])
n = len(commonprefix([p[::-1] for p in pools]))
print(n, n // 4096)
PY
```
