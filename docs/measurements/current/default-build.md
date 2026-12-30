# Default build of Garden, time from empty and after an edit

28.1 s from an empty `_build` on an M5 Max with `-j8`, and 50.9 s when its
G programs came from C. All of `gmake full` took 276.3 s through C. After an
edit of one test, `gmake build` takes 6.6 to 6.8 s and
`tools/build-app.sh` 0.9 to 1.0 s.

- [Dec 29, native G](../native-image-build.md)
- [Dec 29, tests out of the default build](../default-build.md)
