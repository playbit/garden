# 50 rows of 48 glyphs, M5 Max memory Display

Bulk copies cut full composite from 12.39 to 5.44 ms, medians of three boot
means. A window skips readback. Installing the rows takes 62,400 ring bytes
and no client atlas.

In the retained payload study, repeat medians for implicit zero,
direct and dense were 5.815, 5.704 and 5.824 ms with readback. All
three were slower in the first series under heavy load.

- [Dec 19, retained payloads by live count](../scene-dense.md)
- [Dec 18, retained payloads and both frames](../scene-payload.md)
- [Dec 14, GPU readback](../gpu-readback.md)
- [Dec 13, outline cost](../scene-outline-cost.md)
- [Positioned labels](../scene-glyph-runs.md)
