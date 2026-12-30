# A command to an instance on another Mac, warm

`garden run -w 10` 770 ms on a fresh `ssh` connection, 554 ms on a shared
one, 498 ms on the host itself. It sends 1,656 bytes and receives 140.
Medians of five to seven, M5 Max to a loaded M4 Pro at 10 ms ping.

- [Dec 29, instances over ssh](../remote-instances.md)
