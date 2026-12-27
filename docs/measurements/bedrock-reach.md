# 2026-12-27, mailbox reachability, µs per 4,096-endpoint walk

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#bounded-mailbox-reachability)
on 360efd8b3 with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Three boots of one ARM64 executable. Each cell gives the median and
range for ten samples, including scheduling delays. C went first in odd
pairs and the shell with G first in even pairs.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| No root, C | 14.312 (12.708–19.250) | 17.458 (12.083–20.500) | 15.833 (13.750–18.917) |
| No root, shell and G | 51.833 (42.667–59.583) | 48.354 (44.042–61.333) | 49.562 (44.375–64.458) |
| One root, C | 111.083 (88.292–183.583) | 147.750 (88.292–255.375) | 112.688 (43.042–208.333) |
| One root, shell and G | 189.500 (163.875–216.958) | 191.208 (162.250–219.792) | 206.458 (161.000–836.125) |

One timed call walks 4,096 endpoints in a cycle. Each queue has one
message carrying RECV on the next endpoint. Without a root both scans
run, no queue is visited and all endpoints are reported. With one table
receiver on endpoint zero the walk visits all queues and reports none.
The shell calls G 8,195 and 20,483 times respectively.

Divide ticks by 24 to get microseconds. Both paths use one indirect
call site. Timing includes clearing marks, walking and writing the
results. Fixture setup, filling scratch with a sentinel, comparing
bytes and any later discard are outside the timer.

Across 30 pairs per case, median within-pair G/C time ratios were 3.37
(2.22–4.21) without a root and 1.59 (0.74–7.15) with one root. The
shell with G took longer in all 30 unrooted pairs and 25 rooted pairs.
The host was busy and the rooted samples varied widely. The live path
stays in C. No budget changed.

Linked calls and Clang 23.1.5 frame reports bound returning paths.
C uses 80 stack bytes. The shell uses 176 plus 16 for the G leaf,
192 in all. Both paths call a stackless `memset`. G has 1,304 instruction
bytes and no calls. The bounds exclude the timer, ABI probe and fatal
diagnostics.
