# Retained nodes and two frozen frames, 4 KiB pages on the M5 Max Garden VM

Leaving the node and style globals implicitly zero saved 5,961 resident
pages at 32 boxes and 441 at 28,672 full glyph packets, with the same
74 MiB grant. Sharing glyph and crop slots with compact state tags
saved 1,344 KiB linked. Packing frame text saved 3,454 pages at 28,672
boxes over the same store with inline snapshots, none at full text.

At Home's third composite, implicit zeros saved 5,964 pages in the
store and another 3,196 in the kit through C. Native G saved 5,963
and 3,196 respectively. The standalone kit client saved 1,691 pages
through C and 1,692 native. Startup grants stayed the same.

- [Dec 19, scene and kit initialization](../scene-startup.md)
- [Dec 18, scene payloads](../scene-payload.md)
