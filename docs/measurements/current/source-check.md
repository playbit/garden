# Checking a source tree and sharing from it, M5 Max host

Checking all of `src/`, 363 programs, takes 86 G instructions, about 6 s and
93 MB with `lang check`. In the source graph a commit's check takes 50 G.
Publishing Home, 13,374 objects, takes 4.2 G. None of these generates code.

- [Dec 27, checking without generating C](../check-without-emission.md)
