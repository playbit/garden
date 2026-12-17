"""Check the guest's four-image choice using the host decoder from PR 413."""
from hashlib import sha256
from pathlib import Path
import re
import runpy
import sys

# Run from the disposable export. Use the adjacent foundation study's decoder.
case = Path(sys.argv[1])
decoder = Path(__file__).resolve().parents[1] / 'prepared-study' / 'compare.py'
decode = runpy.run_path(str(decoder))['open_result']
rows = [bytes.fromhex(row) for path in case.glob('life*.log')
        for row in re.findall(r'^CHOICE ([0-9a-f]+)$', path.read_text(), re.M)]
images = [row[:32] for row in rows]
assert len(rows) == len(set(images)) == 4
headers, sizes, children = {}, {}, {}
for b, row in zip(images, rows):
    image = (Path('_build/source') / (b.hex() + '.bin')).read_bytes()
    assert sha256(image).digest() == b and image[-140:-132] == b'GRNPRG4\0'
    headers[b] = image[-132:-100]
    sizes[b] = len(image)
    assert row[32] == len(row[33:])
    children[b] = [images[i] for i in row[33:]]

# The guest uses discovery order. Keep the entry first and renumber by B.
order = images[:1] + sorted(images[1:])
index = bytearray()
for b in order:
    index.append(len(children[b]))
    index.extend(sorted(order.index(child) for child in children[b]))
body = b'IDX1' + bytes([len(order), 0, 0]) + b''.join(order) + index
key = sha256(body).digest()
entry, bindings, leaves, edges, _ = decode(key, {key: body}, headers, sizes)
assert not leaves and bindings == {p: b for b, p in headers.items()}
parent, survivor, worker, sibling = [
    (case / (name + '.key')).read_bytes()[:32]
    for name in ('parent', 'survivor', 'leaf', 'other')]
assert entry == parent and set(edges[parent]) == {(1, survivor), (1, sibling)}
assert edges[survivor] == [(1, worker)] and not edges[worker] and not edges[sibling]
before = int((case / 'parent.txt').read_text().split()[2])
after = int((case / 'survivor.txt').read_text().split()[2])
assert before - after == sizes[bindings[parent]] + sizes[bindings[sibling]]
print('indexed bytes', len(body), 'of which indexes', len(index),
      'payload', sum(sizes.values()), 'released', before - after,
      'retained', sum(sizes.values()) - (before - after))
