# Browser cold build of `tests.hello.main`

With two unrelated messages queued in each cell, 5.99 s waiting for new CQ
entries and 20.43 s with the earlier timed wait, one fresh Chromium 149 tab
per build on M5 Max. The patched image without markers took 5.66 s.

- [Dec 11, queued compiler replies](../web-compiler-queued-wait.md)
- [Dec 11, compiler waits and profile](../web-compiler-wait.md)
