# `garden blob put` of a public blob, 5 GiB on a 2 GiB guest

33.9 s, 151 MiB a second, the seal included; the first of two runs. No cell
holds a blob whole, where the source cell gathered it and refused 8 MiB.

- [Dec 9, a blob put and read in pieces](../blob-stream.md)
