# Kick-off prompt for Pong over garden link

Implement the first end-to-end source sharing path in the Garden repository.
Your acceptance test has two Garden instances on one Mac. The recipient starts
with only the source hash of `app.pong.main`, fetches what it lacks through
`garden link`, and runs the exact program after the author goes offline.

Start a separate branch from the revision containing this plan. Read
`AGENTS.md`, `docs/sharing.md`, the Pong track and shared interfaces in
`docs/sharing_plan.md`, and `pong_case` in `lang/test/graph_test.c`. Follow
the source object reader in `lang/source.c`, the owner in `apps/source.c`,
and the existing host build and init start path in `host/macos/cli/mcp.swift`.

Own the object walk, replica-local cache and pins, inventory/bitmap/pack
codec, link integration and recipient build. Start with a reviewable PR
that fetches the pinned graph between independent stores, exercises
interruption and publishes the codec fixture. Then run it between live
Gardens, adapt the build to the verified function name, and exercise
restart, offline launch, pin removal and collection. Preserve authored
history and the recipient's main ref. Report transferred objects and bytes
for both fixture versions and their guest exits (9 and 10).

Use the existing peer port. The AP client can carry the same frames later.
Follow the repo build, guest hello and PR review procedure for each
slice. Your handoff is the frame contract, a runnable two-instance recipe
and the observed results.
