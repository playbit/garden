# Small edits to ordinary files

[Measurements and decision](../../docs/measurements/file-edits.md) for
[M12–13](../../docs/file_system_plan.md#small-changes-to-ordinary-files).
Disposable host experiment. Only feed it generated fixtures. No changes to
the image, filesystem service, persistent formats or transport.

From the Garden root on Apple silicon after `gmake`, with Python 3.10+
and the repository inputs at 64a0c495d, plus these tools, run

```sh
clang -std=c11 -O1 -g -Wall -Wextra -Werror -I. -march=armv8.2-a+crypto \
  -fsanitize=address,undefined -fno-sanitize-recover=all \
  lib/ostore.c lib/sha256.c tools/edit-study/store.c -o _build/edit-store
out=$(mktemp -d)
python3 tools/edit-study/check.py
python3 tools/edit-study/bench.py "$out/records" > "$out/results.csv"
python3 tools/edit-study/branch.py "$out/records"
python3 tools/edit-study/peer.py "$out/records"
python3 tools/edit-study/source.py
for file in "$out"/records/long-8255-*.log; do
  echo "$file"
  _build/edit-store "$file" 64KiB
done
echo "$out"
```

Keep about 1 GiB free. The last command prints the disposable directory.
Use the checkout under test for both the data and the store core. Later
source edits may change the set or positions of the fixture declarations.
A missing marker should fail the run. Check the selected files when
repeating against another revision.

## Reuse

* [inputs.py](inputs.py) yields a case name, a map from file number to
  exact byte strings in order, then groups of edits. Each edit gives the
  starting ordinal, how many spans to remove and a list to insert.
  `body` concatenates them without formatting. The benchmark harness
  alone knows the span boundaries for all three encoders.
* [pack.py](pack.py) has the reference byte operation. Call
  `splice(base_bytes, [(offset, removed_length, inserted_bytes), ...])`.
  Use strictly increasing starts, nonoverlapping cuts, one base and one
  coordinate system. Combine insertions at the same position first.
  `encode_ranges` and `decode` need no language data. Group framing is
  little-endian. A stamp is a unique writer and serial pair in one
  trusted scope. It also identifies an exact retry. A view validates
  everything in memory before installing any changes. A separate field
  holds the placement, with the empty name a deletion witness.
* [check.py](check.py) checks byte splices against a mutable array edited
  from the right, reopens torn groups, invokes the store's ordered page
  cuts, and permutes offline deliveries. [source.py](source.py) hands
  three versions of one namespace to the real graph CLI. Running it
  directly measures a separate host graph control.
* [bench.py](bench.py) writes journals and compares every edited body
  after publication, then checks the final state after replay.
  [branch.py](branch.py) exercises shared ancestry and a late delivery.
  [peer.py](peer.py) sends complete journal frames over a socket pair.
  Both processes append and fsync their own copies. The receiver replies
  with the current body digest before fsync and one byte afterward.
* [store.c](store.c) accepts any sequence of positive u32 lengths followed
  by that many bytes, at most 2 MiB each. Use the same probe on new
  encoders. The first frame gets its own object. `1` uses an object per
  edit, `64` groups up to 64 per object and `64KiB` closes an object
  before crossing 65,536 bytes, allowing a bigger frame alone. All
  three flush per edit. `64 batch` flushes once per pack. `cut` instead
  appends the second of two frames to the seed's own page, reopening
  after each page write. The host knows the pack lengths from the input.
  A real store reader would need framing and discovery of the committed
  end, including the end of the last partial page.

## Reading the CSV

Each row is one fresh trial. Byte counts include frame lengths. `seed` and
`history` are disjoint. `payload` includes operation-specific metadata
in that history. `allocated` is st_blocks × 512 for the whole host log.
`first_ns` and `last_ns` are median validation, installation and buffered
append for the first and last 64 edits, excluding encoding, checkpoints
and fsync. No concurrent writer.

The main store columns use 64 edits per object. Page counts use 4 KiB.
`seed_pages` and `total_pages` include both metadata copies. `reads`,
`writes` and `syncs` count the device boundary after seed through final
flush. The active block stays resident. `open_reads` counts a fresh
store open. `scan_reads` then looks up and byte-compares all packs,
including the seed. The separate verification walks at seed and reopen
check all reachable pages outside these counters. `individual` reports
total pages with one object per edit for short cases. `batch_writes`
counts page writes when waiting for the whole pack. A refused leaf
reservation there prints `capacity`. Other failures stop the run.

Cold columns time rebuilding a view from a host log, separately from
Garden store I/O. The replay child reports min, median and max ns,
process high-water RSS in bytes on macOS, live and peak traced Python
bytes in a separate pass and the size of the receipt dictionary with
keys and digests. For long histories `snapshots` sums all snapshot writes,
`snapshot` is the one retained, `tail` counts the remaining journal bytes
and `fast_ns` and `fast_peak` describe rebuilding the current bytes only.
