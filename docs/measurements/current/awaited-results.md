# Awaited coroutine results, bytes copied and nanoseconds in native G

An awaited result of 1 MiB is used without copying it, on one stack where an
array took three. Starting a coroutine and reading the 1 MiB it returns takes
22% less time than before. An option that is kept, and an assignment to an
existing variable, still copy.

- [Dec 27, awaited results taken over](../awaited-results.md)
