# Mac pointer delivery, built-in trackpad on M5 Max

With Home rendering, median macOS event time to compositor queue was
0.667 ms for movement and 0.551 ms for scrolling. Dispatching queued
events when Quartz saw a button change reduced the median for buttons
from 4.208 to 1.185 ms on an idle Mac. With rendering off,
the process-local Quartz callback led AppKit by a median 4.392 ms for
matched moves and 3.463 ms for matched scrolls.

- [Dec 18, button dispatch in rendered Home](../quartz-button-drain.md)
- [Dec 18, Quartz pointer delivery](../quartz-pointer.md)
