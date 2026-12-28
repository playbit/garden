# 2026-12-27, discard through endpoint teardown, µs per 120 queues

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#discard-unbinding-and-pair-teardown-together)
on 901597269 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Each queue holds one message. The first 119 messages each hold the last
RECV on the next queue. The first message is pending and carries a
charged Space grant. The first two messages each carry the last hold on
a pooled blob table. Together the two tables bind SEND on all 120 peers.
One share pays for the pairs and table Memory, another for the bindings.
Both have the same parent.

Three boots of the same executable. Each entry gives the median and
range for ten samples including scheduling delays. C went first in odd
pairs of samples and the shell with G first in even pairs.

| Result and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Free all, C | 8.917 (8.625–48.125) | 10.062 (9.083–10.875) | 9.375 (8.750–10.417) |
| Free all, shell and G | 14.875 (14.083–24.625) | 16.500 (14.708–17.625) | 15.208 (14.500–17.500) |
| Keep all, C | 5.688 (5.500–6.417) | 6.292 (5.625–6.750) | 6.417 (5.333–7.125) |
| Keep all, shell and G | 10.625 (10.208–15.833) | 11.708 (10.708–17.583) | 13.625 (10.292–16.208) |

Divide ticks by 24 for microseconds. Each timer covers one indirect
call through the final store notification request, including refunds,
clearing two 64 KiB units and recording effects. Setup, byte comparison
and actual callback delivery are outside the timer.

The shell makes 484 G discard calls, 123 unbinding calls, two table
releases and 245 decisions about released holds and pass boundaries.
With no outside SEND, teardown takes 241 calls and pair release takes
240. With an outside SEND on every peer, teardown takes 121 calls and
keeps every pair. The median within-pair G/C time ratios across 30
pairs each were 1.65 (0.31–2.86) and 1.95 (1.64–2.81). The shell with
G took longer in 29 and 30 pairs respectively. Live Bedrock stays in C.
No budget changed.

## Returning stack bounds

Linked calls and Clang 23.1.5 static frame reports give a 272-byte
C bound. The driver uses 32 bytes, discard 128, the last-hold helper
48 and object release at most 64 including its callees. The shell
uses 80 bytes plus at most 192 for one pass, 64 for the last-hold
helper, 176 for release and 16 for its G call, a conservative 528
bytes. This counts the longest pass together with the longest release
even though only the shorter discard pass can free a table. The new
G function returns before release, uses 32 stack bytes and has 584
instruction bytes. Bounds exclude the timer, ABI probe and fatal paths.

## Earlier cases in the same executable

The separate discard and reachability cases stop before the new
last-hold helper. The C discard frame is now 128 bytes. With its
callees that gives 192 bytes, or 224 with the reachability driver.
The corresponding shell bounds remain 224 and 400. Across the same
three boots, median within-pair ratios and ranges were as follows.

| Case | Median G/C | Range | G longer out of 30 |
|---|---:|---:|---:|
| 8,192 buffered messages | 2.58 | 0.11–9.99 | 27 |
| 8,192 messages in a cascade | 2.09 | 0.75–8.60 | 28 |
| 512-endpoint cycle, drain | 3.44 | 3.01–5.07 | 30 |
| 512-endpoint cycle, keep | 2.27 | 1.76–11.13 | 30 |
