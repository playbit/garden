# ui-assets

`gen.swift` writes the kit's font and icons as source in the app
language: `src/std/text/departure.g` (`std.text.departure`) and `src/std/ui/icons.g` (`std.ui.icons`),
docs/home.md 5. It is run by hand on a Mac, from the repository's root,
when the font or an icon changes:

```
swift tools/ui-assets/gen.swift [font=<otf>] [icons=<png>] [list=<txt>] [out=<dir>]
```

Nothing in the build runs it: what `make` reads is the source it wrote,
which is committed. Run `_build/lang check src` after it.

## Inputs

- **The font**: Departure Mono by Helena Zhang, from
  <https://departuremono.com>, version 1.500. The tool reads
  `~/Library/Fonts/DepartureMono-Regular.otf` unless `font=` names
  another file; the file is not in the repository. Its licence, the SIL
  Open Font License 1.1, is `DepartureMono-LICENSE.txt`, taken from the
  release's archive. The tool fills the outlines of code points 32 to
  126, as CoreText gives them at the font's design size, 11, into cells
  of the advance, 7, by the ascent and the descent, 11 and 3: 7 by 14,
  the baseline under row 10. It
  refuses unless every point of every outline is on the pixel grid and
  the antialiased drawing covers every pixel all or not at all, so that a
  pixel on or off is the font as designed.
- **The icons**: `icons.png`, the design's 71 icons of 16 by 16 units,
  black on RGB 245, 245, 245, exported from the design at 4x (the
  component set "icon 16x16" of the Figma file, as a PNG at scale 4:
  1472 by 960 pixels), so that an icon is 64 by 64 pixels and whole at
  every scale of the display up to 4. `icons.txt` names each and gives
  the top-left corner of its cell in units; its order is the atlas's. A
  pixel's alpha is `(245 - luminance) / 245`, clamped and kept in 16
  levels, and an icon is written as runs of a level. The tool refuses
  when an icon has ink in the eight units around its cell.
