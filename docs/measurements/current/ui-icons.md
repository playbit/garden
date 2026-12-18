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
two extra presents. Keep raster until a collection is measured.

- [Dec 18, filled artwork and storage](../icon-art.md)
