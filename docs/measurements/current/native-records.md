# Task and Channel records of a native G cell

A task record is 536 bytes, from 1,552, now that the cases of a `select` lie
in its frame. 1,000 waiting tasks hold 0.5 MiB of records by that size.
[2027-01-01, room for a select's cases](../select-storage.md#with-records-in-tables-that-grow)

A Channel record is 160 bytes. 10,000 idle Channels hold 1.5 MiB of records
in a trial build without the limits, and the cell keeps their blocks, 2.5 MiB,
after they close. Blocks of task records stay with the cell in the same way.
M4 Pro. [2027-01-01, tasks and Channels in tables that grow](../native-record-tables.md#live-and-retained-records)
