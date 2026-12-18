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
