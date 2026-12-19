# Mac pointer delivery, built-in trackpad on M5 Max

With Home rendering, median macOS event time to compositor queue was
0.646 ms for movement and 0.571 ms for scrolling. With rendering off,
the process-local Quartz callback led AppKit by a median 4.392 ms for
matched moves and 3.463 ms for matched scrolls.

- [Dec 18, Quartz pointer delivery](../quartz-pointer.md)
