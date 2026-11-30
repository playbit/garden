# 2026-11-09, M6 step 5, the agent's instances go with the agent

A Claude Code run on 2026-11-09 left its instance up after the CLI had
quit, since `garden mcp` exited on stdin's end and left the instances
alone by design. Now the server halts the instances it booted when its
client closes stdin or the host sends SIGTERM, SIGHUP or SIGINT (a
`sigaction` without `SA_RESTART`, so the poll returns and the loop ends
the server between requests).
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), offscreen,
incognito.

| Measure | Result |
|---|---|
| stdin closed after a `garden_boot` | the instance halted and the server gone 108 ms after the close; `sv: halt` in the console; no pid file |
| SIGTERM, then SIGHUP, after a `garden_boot` | 111 and 109 ms to the same end |
| an instance booted by `garden boot`, the server only pinged it | the server gone at once on stdin's close; the instance still answered a ping, halted by hand after |
| `garden_boot` then `garden_halt`, then stdin closed | the server gone in 2 ms: a halted instance is not halted again |
