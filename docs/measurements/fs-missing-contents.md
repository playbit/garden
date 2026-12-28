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
| A copied folder | 1,010 | 46.6, 49.8 s | 48.7, 52.5 s | 0.14, 0.14 s | 2.3, 1.8 s |
| A new branch | 2,111 | 5.9, 8.9 s | 9.7, 16.3 s | 0.10, 0.10 s | 6.5, 7.1 s |
| A new branch after three such copies | 4,131 | refused | refused | 0.39 s | 42 s |

Two boots each, turn about, and one for the last row. The owner's time is what
it spends admitting the record and choosing the next question. Nothing else in the
project is served meanwhile.

Most of what is left is round trips through the relay of
`tests/fs-replicas.py`, one for each question. The sender spent 2.5 s on 11,000
answers.

With all ten sessions in use, nine asleep in waits, a project's owner holds
at most 50 data stacks while such records arrive, one more than on main. That
one is the list. A cell has 64.
