# 2026-11-16, lang A12: a str argument, and a copy of records that hold slices

The usual machine (docs/measurements/README.md): Apple M5 Max, macOS
27.2, the Garden image with Linux 7.3.3, 4 KiB host pages, under
Virtualization.framework with nested virtualization, 4 CPUs and
2,048 MiB, the memory display, each run on a clone of the store
(`incognito=1`).

A12 (docs/lang_plan.md) brings `slice T`, 16 bytes, and `str`, which is
`slice byte`: a local or a parameter is a borrow that copies nothing,
and a record holds one as a field with its elements behind it, or in
the second part of a buffer's stack (docs/lang.md 3, "Slices"). A copy
of such a record writes the record and its live elements, each slice's
put behind the copy's top (lang/emit.c, `slice_decl`, `holder_fns`).

## Method

`src/tests/slicebench.g`, `./run.sh incognito=1
_build/tests/slicebench.g.bin`, three boots one after another. Every
number is the best of three runs inside a boot, timed with the counter
at 24 MHz; the range is over the boots.

- **An argument:** a function that reads one byte of its argument, at
  `i % len`, called a million times with the bytes of a buffer, 100,000
  times at 4 KiB: once as a `str` parameter, a borrow of the buffer, and
  once as an `arr byte` parameter, which the call copies onto the
  parameter's data stack (lang.md 3), from an `arr byte` made once.
- **A copy:** `let c = people` of a `buffer` of 10,000 records, against
  the same names in counted buffers. `Person` is `rec name str, age int,
  email str`, 40 bytes. `Fixed` is `rec name buffer 32 byte, age int,
  email buffer 32 byte`, 88 bytes. Short names are 7 to 9 bytes, in the
  slice's 16; long names 24 to 30, behind the records, each run of
  elements at a multiple of 8.

## Results

| measurement | three boots |
|---|---|
| a `str` argument of 16 bytes, a call | 0.6 to 0.7 ns |
| an `arr byte` argument of 16 bytes, a call | 0.9 to 1.1 ns |
| a `str` argument of 256 bytes | 0.7 ns |
| an `arr byte` argument of 256 bytes | 2.6 to 2.7 ns |
| a `str` argument of 4 KiB | 0.6 to 0.7 ns |
| an `arr byte` argument of 4 KiB | 41.7 to 42.1 ns |
| a copy of 10,000 `Person`s, short names: 400,000 bytes | 14.1 to 15.1 µs, 1.4 to 1.5 ns a record |
| a copy of 10,000 `Fixed`s, the same names: 880,000 bytes | 13.1 µs, 1.3 ns a record |
| a copy of 10,000 `Person`s, long names: about 1,017,000 bytes | 52.6 to 56.5 µs, 5.2 to 5.6 ns a record |
| a copy of 10,000 `Fixed`s, the same names | 13.1 to 13.2 µs, 1.3 ns a record |

## What to take from it

- A `str` argument costs the same at every length, the 16 bytes passed
  in two registers and the call's own work; an `arr byte` argument
  costs its copy, 10 ns a KiB at 4 KiB. That is what a literal passed
  to a function cost before A12 wherever the parameter was an `arr
  byte`, and what `copy` of a `str` costs now.
- A copy of records whose strings fit 16 bytes is as fast as one of
  counted buffers, though it calls `g_slice_keep` for each slice: the
  records are less than half the bytes.
- A copy of records whose strings do not fit costs 4 ns a record more:
  each long slice is a put, the holder's top found from the address, a
  bound checked and a `memcpy` call of 24 to 32 bytes, two a record. A
  counted buffer copies its 32 bytes whatever the name's length, and
  holds no name longer than 32.

Not measured: a copy whose source holds dead elements, which a copy
does not read; an assignment to a slice field, which is one put; a
borrow of a field, a branch and two stores.
