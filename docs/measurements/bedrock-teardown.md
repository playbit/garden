# 2026-12-27, final endpoint teardown, µs per 8,192 pairs

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#final-endpoint-pair-teardown)
on 4850a4d7b with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Each batch starts with 8,192 two-way pairs charged alternately to two
shares with a common parent. With both ends listed, the loop pops
16,384 indices, frees 8,192 pairs and skips 8,192 cleared rows. The
shell calls the G teardown function 16,385 times including the stop
and the G release function 16,384 times. With one end listed and the
peer holding SEND, the shell makes 8,193 teardown calls, keeps all
pairs and makes no release calls.

Three boots of one isolated executable. Each entry gives the median
and range for ten samples, including scheduling delays. C went first
in odd pairs of samples and the shell with G first in even pairs.

| Worklist and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Both ends, C | 287.688 (278.833–294.000) | 253.208 (248.417–1,513.792) | 264.708 (261.208–625.875) |
| Both ends, shell and G | 364.271 (353.292–377.000) | 324.521 (305.167–1,083.458) | 326.167 (320.917–334.208) |
| Held peer, C | 42.792 (39.458–51.625) | 34.583 (33.625–36.708) | 37.354 (32.708–68.292) |
| Held peer, shell and G | 71.500 (62.417–98.292) | 57.292 (56.875–78.333) | 64.479 (59.958–231.542) |

Divide ticks by 24 to get microseconds. Each timer covers one indirect
call for the whole worklist, including recording each decision and any
refunds and row clearing. Setup and byte comparison are outside the
timer. The trial starts after queue drain and unbinding and stops before
store notification.

Across 30 pairs of samples per case, the median within-pair G/C time
ratio was 1.26 (0.22–4.36) for both ends and 1.68 (0.97–6.07) for a
held peer. The shell with G took longer in 28 and 29 pairs respectively.
The live path stays in C. No budget changed.

Linked calls and Clang 23.1.5 static frame reports bound returning paths.
C uses 96 bytes for the loop, 32 for pair release, 48 for entry release
and 16 for share subtraction, totalling 192. The shell uses 160 plus
176 for the [release shell](bedrock-release.md) and 16 for its G call,
totalling 352. The new G teardown function has 588 instruction bytes
and uses 16 stack bytes. It returns before release starts. The bounds
exclude the timer, ABI probe and fatal diagnostics.
