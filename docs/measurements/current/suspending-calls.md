# Suspending calls, C frames and native image bytes on M5 Max

One yield behind 13 two-way calls produces 8,192 resume sites and a
512 KiB C frame. At 14 levels C emission fails. The native binary grows
by 1,920 bytes from zero to 14 levels. Sharing the filesystem request
path saves 1,824 native binary bytes in Home. In C, repeated copies of
functions that wait are 26% of what Home's drawings program generates.

- [Dec 27, one filesystem request path](../fs-request-path.md)
- [Dec 27, suspending calls](../suspending-calls.md)
