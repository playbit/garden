# Task and Channel records of a native G cell, M4 Pro

A task record is 1,536 bytes and a Channel record 160. 1,000 waiting tasks
hold 1.5 MiB of records and 10,000 idle Channels 1.5 MiB, in a trial build
without the limits. The cell keeps their blocks, 1.5 and 2.5 MiB, after they
end. [2027-01-01, tasks and Channels in tables that grow](../native-record-tables.md#live-and-retained-records)
