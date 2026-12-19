# Retained nodes and two frozen frames, 4 KiB pages on the M5 Max Garden VM

With implicit zero initialization, direct slots saved 245 pages over
inline storage in Home. Packing live slots saved another seven pages
there and 1,785 pages when cycling one glyph through all 28,672 ids.
Direct and dense retained the same startup grants.

Leaving the node and style globals implicitly zero saved 5,961 resident
pages at 32 boxes and 441 at 28,672 full glyph packets, with the same
74 MiB grant. Sharing glyph and crop slots with compact state tags
saved 1,344 KiB linked. Packing frame text saved 3,454 pages at 28,672
boxes over the same store with inline snapshots, none at full text.

- [Dec 19, retained payloads by live count](../scene-dense.md)
- [Dec 18, scene payloads](../scene-payload.md)
