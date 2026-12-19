# UI icon acquisition on the M5 Max, Garden VM

From the window size reply to first submission, a remote window
without icons took 40 µs at the median. With icons it took 1,980 µs.
Icons added on frame five took that submission to 1,770 µs, then
23 µs unchanged. One 2.5 MiB image per connection that uses icons,
none for a window without them.

- [Dec 18, acquire the atlas on first use](../ui-icons.md)

In a separate geometry test, 41 filled paths took 49,184 bytes packed
or 68,608 bytes aligned individually. The input differs from the live
icon set. [Dec 18, outline preparation](../icon-outlines.md)

For 36 common icons, compact paths cost 11,532 B and prepared geometry
42,040 B. The prepared native client saved 17,264 executable bytes and
read the records in 6 µs versus 1,669 µs to prepare them. Both uploaded
58,368 B with the same pixels at four scales. Separate resources needed
two extra presents. Keep shipping raster until the artwork is complete
and the designer has checked the small strokes.

- [Dec 18, filled artwork and storage](../icon-art.md)

The [Dec 18 collection experiment](../outline-collections.md) drew
all 41 prepared shapes from one 50,176-byte texture and one slot per
sender. Local Home took 4.20 ms per warm frame with the collection and
4.17 ms with the stock image. Both used 433 draws for 216 alternating
icons and labels. Keep the glyph cache separate on this evidence.

The [Dec 18 standalone generator](../icon-generator.md) reproduced the
41 drawings in 50,176 bytes including the directory and row padding.
36 of 71 stock names and 22 of Home's 42 named icons are ready.
Review the 1.5× weight and resolve the remaining artwork before cutover.

The [Dec 18 scene implementation](../scene-collections.md) shared one
50,176-byte upload between two senders and dropped the geometry mapping
after upload. The alternating list took 6.25 ms through readback with
one collection and 7.10 ms with 41 singleton collections. Both took
433 draws. The kit and Home still use the raster atlas.

[Dec 18, single drawings at word zero](../outline-admission.md)
preserved the original writer and prepared bytes. Sending the 41
drawings individually used 68,608 bytes, one row less than the
two-word control. The indexed set stayed at 50,176 bytes. The store
now keeps a verified count and one start per drawing.
