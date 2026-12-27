# 2026-12-26, Home's documents in Home

Garden VM on an M5 Max, macOS 27.2, 16 KiB host pages, 3 GiB and offscreen,
EL0 cells. Other builds kept the Mac at a load of 40 to 120, so compare
the columns and not the absolute times. Today is Home at 704969027, where the Clock,
the Appearance document and the open theme each have a cell. The branch
keeps all three in one coroutine of Home. The data stacks were counted
again on December 27 against main at baff24539, whose compiler [reads
arguments in place](borrowed-arguments.md) and whose Home can open projects.

## Data stacks

Each coroutine reserves a consecutive run of its cell's 64 slots for
as long as it lives. An instrumented runtime printed the reservation at
every start and end. It agreed with the compiler's report in each state.

| Reserved slots | Main | Branch |
|---|---:|---:|
| No drawing open | 44 | 47 |
| Six drawings, Clock and theme | 56 | 53 |
| Reconciling while the sixth opens | 59 | 57 |
| Six drawings and four projects | 64 | 53 |
| Six drawings and eight projects | ends Home | 53 |
| Six drawings and a reply from Home's model, counted only | 61 | 58 |
| The same, reconciling during a refresh, counted only | ends Home | 63 |

- **The documents cost 3 slots.** Their coroutine takes 4, and the one that
  starts it needs 1 less. Two other coroutines gave back more:
  a drawing's input relay kept two copies of each message, and now keeps
  one. The watch on a project's cell held 2 slots for its last message,
  and now starts a coroutine to send it.
- **Main's Home ends here.** With six drawings open, the fifth project
  gives `stacks: spawn coro watch needs 2, none left`.
- On the compiler before that change, and without the two savings, the
  branch held 64 slots with six drawings, and nothing else could start.
- **Little is left at the worst.** At 63 slots, a project's cell that ends
  asks for 2 and ends Home.
- Reconciling a drawing with two unmerged versions was forced by a scratch
  build for every drawing. No drawing with two versions was made. No model
  ran, so its reply is the compiler's count of 5 slots.
- **Room in total is not enough.** A first version started a coroutine for
  each request and each wait. It ended Home with 56 slots taken and
  5 asked for, with no drawing open, since no 5 free ones were adjacent.

## Cells, memory and code

| | Today | Branch |
|---|---:|---:|
| Cells, no drawing open | 10 | 8 |
| Cells, six drawings and a theme | 23 | 20 |
| Channels in Home, no drawing | 25 | 29 |
| Channels in Home, six drawings and a theme | 75 | 73 |
| Memory held, no drawing | 202.8 MiB | 192.8 MiB |
| Memory held, six drawings | 413.7 MiB | 404.5 MiB |
| Home's binary, December 27 | 3,191,420 | 3,190,052 |
| Program built on the device | 173,432 | 114,824, run once a document |

The source did not shrink. `document.g` went from 323 to 412 lines of
code, 25 of them to read the earlier stores, and `appearance.g` from 344
to 329.

## Time

Two fresh disks for each, turn about, with 20 saves on each.

| | Today | Branch |
|---|---:|---:|
| First start to the file list | 3.7 to 3.8 s | 2.6 s |
| Later starts | 0.88 to 0.91 s | 0.86 to 0.92 s |
| Press to **Saved**, median of each run | 75 ms | 73 to 77 ms |
| Longest wait of Home's loop, first save | 1.8 to 2.9 ms | 12 to 16 ms |
| Longest wait of Home's loop, later saves | 2.1 to 3.8 ms | 2.4 to 6.4 ms |

- **The first start** no longer builds the document program before the
  list. It builds the reader after it. One start took 2.0 s when the
  first had been stopped before that.
- **The first save** commits twice to remember its new file. That stops
  the whole cell. Later saves commit nothing in Home. Opening another
  theme commits once, which was not timed by itself.
- The loop's wait is how late a 2 ms timer in Home woke. Three disks each
  before the review's fixes gave 10 to 18 ms for the first save and up to
  11 ms for a later one.

## What was exercised

`home_clock` and `home_appearance` ran twice each on one disk: two
desktops, another editor, a stale save, a rename, malformed text, a
removed file, a creation known only by its receipt, an earlier choice
that could not be read, and 100 saves with every other filesystem session
taken. A document waiting for a session is looked at again on time while
Home is busy. The version before the review hung there.
`tests/home-settings.py` ran with six drawings open. A scratch script also
did these, on the branch:

- F12 faulted Home twice. The clock and theme came back both times, and
  the next save worked.
- A document was closed and opened again while its earlier choice was
  read, with that read slowed to 500 ms. The version before the second
  review lost its text there.
- A project's cell was stopped. Home started it again and its page still
  listed the project's files.
- Today's Home made both documents. The branch took over its disk, found
  both, saved, started again, and today's Home then read the same files.
  This found that a root's name depends on the entry's namespace, so only
  the earlier program itself can read the earlier store.
