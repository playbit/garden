# Preparing one program from a pinned project, prototype, M5 Max

`tests.hello.main` took a 13 ms pin and 22 ms from Garden's tree, and a
55 ms pin and 27 ms from one of 15,507 files. Both read two files.
Capturing Garden first took 541 ms, and the larger tree cannot be captured.
With 3,000 files of artwork beside the source, Hello took 122 ms.

A preparer that asks for several namespaces at once has the same reads and
trips. Home took 205 files and 1,960 trips. Its time was not measured on a
quiet machine.

- [Jan 1, several namespaces at a time, trips and calls](../pinned-namespace-reads-guesses.md)
- [Dec 31, a listing or a file at a time](../pinned-namespace-reads.md)
