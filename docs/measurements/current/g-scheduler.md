# G scheduler, 250 ms behind an unread message

Waiting cell CPU and doorbells fell from 81,946 µs and 150,269 to 160 µs and
13 for a deadline, from 90,165 µs and 152,423 to 176 µs and 20 for a loan
return. Medians of five pairs on M5 Max.

- [Dec 14, G scheduler](../queued-wait.md#a-blocked-reader)

## A native cell that is never idle

Built by the native compiler, a 1 ms timer was at most 2.4 ms late beside a task
that reads a stream without a pause and works 50 µs on each message. Before,
it never fired. M5 Max, three runs. Other runs saw 2.7 and 4.3 ms.

- [Dec 29, turns in a busy cell](../native-turns.md)
