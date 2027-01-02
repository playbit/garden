# Task and Channel records of a native G cell

A task record is 560 bytes and a Channel record 240. 1,000 waiting tasks hold
547 KiB of records and 27 MiB of machine stacks. 10,000 idle Channels hold
2.3 MiB, and the cell keeps their blocks, 3.7 MiB, after they close. Blocks of
task records stay with the cell in the same way. M4 Pro.
[2027-01-01, no limits on tasks and Channels](../native-capacity.md#live-and-retained-memory)
