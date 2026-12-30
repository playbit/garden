# Default build of Garden, time from empty and after an edit

433 s of processor time from an empty `_build`, and 3,001 s with the test
programs and host tests of `gmake full`. After an edit of one test, 21.8 s
for `gmake` and 0.8 s for `tools/build-app.sh`. M5 Max, `-j6`, loaded.

- [Dec 29, tests out of the default build](../default-build.md)
