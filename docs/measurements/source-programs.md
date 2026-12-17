# 2026-12-16, Finding programs by function, guest latency and memory

[Milestones 12–13](../source_plan.md#finding-programs). Same M5 Max,
Darwin 27.2.0, offscreen EL0 guest and [procedure](source-find.md)
as the definition search trial. These are sequential runs in three
builds. The first two columns reuse that trial on identical input.
The last uses the revised checkout with 8,561 definitions. Time the
entire CLI request to the guest including formatting and transport.
Cold means the first search after boot. No desktop rendering.

| Median ms (range) | Before #367 | Headings only | After removing advertisements |
|---|---:|---:|---:|
| First `find main main`, 3 boots | 1,450 (1,358–1,467) | 147 (145–148) | 146 (146–147) |
| Four repeats per boot, 12 | 1,240 (1,211–1,347) | 5.70 (5.31–6.34) | 5.70 (5.33–6.70) |
| Include references, 3 | 1,223 (1,211–1,293) | 1,241 (1,192–1,257) | 1,205 (1,201–1,211) |
| `hash main tests.clicker.main`, 3 | 41.6 (41.0–41.8) | 41.1 (40.2–41.7) | 41.5 (41.5–42.6) |

All three found 254 function headings. Removing the six constants
left 20 referring sites instead of 26. Skipping reference lookup
accounts for the improvement. Removing the adapter saved 1,568 bytes
in the Source image (937,856 to 936,288). Source held 197,133,170 bytes
before browsing and 236,979,058 after the first and subsequent searches
in all builds, per `garden_cells`. This measures charged memory, not
peak allocations. [#363](source-discovery.md) had already removed the
persistent index and its workspace.

## Checking independence

Import the tree from `f978401c` into an empty graph and commit. Import
the revised tree into the same session with the same C binary leaves.
Removing the prelude record and six constants alone gave seven deletions.
The final diff also changes `std.gateway.SourceOp` and `sys.home.sample.node`.
Keep namespace comments separate from the following definitions. Sketch
uses a one-line namespace comment in place of its constant.

Compare graph hashes and `lang build` output at both revisions for
Sketch, UI Gallery, Clicker, Color Atlas, UI Assets and UI Demo. All six
kept both hashes and identical C. Compare `lang mains`, `lang hash` and
`lang build` on both directories for the wider effect.

- All 254 names and entry text hashes matched. 247 code hashes and
  243 generated C files matched byte for byte.
- Gateway, Home and the five tests `home_panel`, `home_source`,
  `home_services`, `reach` and `saved_program` reach the changed
  operation enum. Their code hashes and C changed.
- Four object-field tests kept their code hashes. Only the
  [binary-local root tokens](../../cell/obj.h) in their C changed.
  Each decreased by six. These are compiler definition numbers used
  within the running binary. The stored object identifiers are separate.
