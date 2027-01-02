# G scheduler, 250 ms behind an unread message

Waiting cell CPU and doorbells fell from 81,946 µs and 150,269 to 160 µs and
13 for a deadline, from 90,165 µs and 152,423 to 176 µs and 20 for a loan
return. Medians of five pairs on M5 Max.

- [Dec 14, G scheduler](../queued-wait.md#a-blocked-reader)

## One wait in native G

A number sent to a coroutine and back takes 59.1 ns when it waits with a
plain receive, 79.3 ns with a `select` of 2 and 316.7 ns with one of 32.
Keeping the cases in the frame of the `select` and not in every coroutine's
record changed none of these. M5 Max at a load of 96 to 139, medians of 12 pairs.

- [Jan 1, room for a select's cases](../select-storage.md#with-records-in-tables-that-grow)

## A native cell that is never idle

Built by the native compiler, a 1 ms timer was at most 2.4 ms late beside a task
that reads a stream without a pause and works 50 µs on each message. Before,
it never fired. M5 Max, three runs. Other runs saw 2.7 and 4.3 ms.

- [Dec 29, turns in a busy cell](../native-turns.md)
