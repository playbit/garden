# 2026-12-27, a peer's record that lacks a thousand files

[M5 Max Garden VM](README.md#november-2026-mac-setups), two linked guests, Mac
target, C path. Main is `f31daff3d`. Other work ran on the machine.

A project's owner asks for the contents a received record needs, one question
at a time. Main admitted the whole record again after each answer. Now one
admission lists all that the record needs.

The project has a branch with a folder of 1,011 files. The first record copies
that folder, and every copy has contents of its own. The second starts a
branch that needs all contents so far. The other end answers each question
with `GONE`, so no file travels. A thousand contents that do travel take the
same path in the owner, plus their own bytes.

| Record | Questions | Main, owner's time | Main, in all | Now, owner's time | Now, in all |
|---|---:|---:|---:|---:|---:|
| A copied folder | 1,010 | 31.2, 44.0 s | 32.2, 45.7 s | 0.10, 0.13 s | 1.2, 1.4 s |
| A new branch | 2,111 | 3.3, 4.8 s | 6.0, 7.8 s | 0.08, 0.10 s | 4.0, 4.9 s |
| A new branch after three such copies | 4,131 | refused | refused | 0.30 s | 23 s |

Two boots each, turn about, and one for the last row. The owner's time is
what it spends answering that the record is complete: admitting it and choosing
the next question. Nothing else in the project is served meanwhile.

Most of what is left is round trips through the relay of
`tests/fs-replicas.py`, one for each question. The sender spent 2.5 s on
11,000 answers.

## Data stacks and size

Data stacks that a project's owner holds at most while a linked peer sends it records,
with all ten sessions in use and nine of them asleep in waits. A scratch
runtime printed each new highest count. The one more is the list. A cell has 64.

| `sys.fs.peer.main` | Main | Now |
|---|---:|---:|
| C path | 49 | 50 |
| Native G | 52 | 53 |

| Binary, bytes | Main | Now |
|---|---:|---:|
| `sys.home.drawings.volume.main`, C path | 1,118,724 | 1,119,172 |
| `sys.home.drawings.volume.main`, native G | 1,080,904 | 1,082,136 |
| `sys.fs.main`, C path | 1,093,636 | 1,094,308 |
| `sys.fs.main`, native G | 1,041,656 | 1,042,664 |
