# Data stack slots, host compiler on arm64 macOS

Home reserves 20 static slots. A pathless `std.fs.wait` takes four, from
six. Ten filesystem sessions and workers budget 62 of 64 slots locally and
64 on the peer. These are compiler counts. Runtime peaks remain open.

- [Dec 26, arguments read in place](../borrowed-arguments.md)
- [Dec 26, disjoint buffers and Home's Clock watcher](../data-stack-demand.md)
