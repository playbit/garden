# Kick-off prompt for Share and Add in Home

Implement Share and Add by hash in Garden Home. Own the user-facing path and
the [first clean-Mac acceptance test](../../docs/sharing_plan.md#first-acceptance-test).
Open a focused PR following AGENTS.md, with screenshots of both sides.
Start with two named development profiles, the existing host SDK and the
existing relay. The bundled-compiler agent and the optional Playbit sign-in
agent can both work in parallel.

1. In Home, let the author select a committed runnable function, publish its
   exact **source hash** and copy its full base58 spelling to the Mac clipboard.
   Use the selected revision even if the branch subsequently moves. Tell
   the author to keep Garden online to serve it. In the recipient's Home,
   wire up **Add by hash** with real macOS paste. Validate the input and
   show the hash, a verified name when available, and Cancel and Add.
   Cancel before confirmation must leave the store untouched.
   [Home source browser](../../src/sys/home/source.g) · [Home design](../../docs/home.md)
2. Call the existing source owner for publish/add/status and durable pins.
   Check locally first. For a missing hash, hand off to the optional sign-in
   flow if needed, retain the confirmed hash and continue once connected.
   Keep Garden usable signed out. Show waiting, transfer and build status,
   visible errors and retry. After verified installation, use Home's host
   Run path to build **by that hash** and start a compositor client. Provide
   a way to play the pin again offline. A repeated Add reuses the same pin
   and leaves the friend's source branch alone.
   [Source operations](../../apps/source.c) · [Gateway](../../src/std/gateway.g) · [Home's agent service](../../host/macos/cli/agent.swift) · [Run by hash](../../host/macos/cli/mcp.swift)
3. Use the existing AP client, source-pack frames and one-active-topic
   behavior. Extend the Home bridge only for operations this flow needs.
   Reuse clipboard and sign-in integration where available. Coordinate with
   the optional sign-in agent on the prompt, guest connectivity and packaged
   boot roles. You can test Share/Add with enrolled profiles while ordinary
   account admission is being qualified.
   [Guest AP client](../../ap/guest.md) · [Two-profile recipe](../../docs/running.md#share-a-program-between-two-gardens)
4. Run the combined acceptance with the compiler agent's release zip and
   the sign-in integration. After the zip is built, change Clicker's on-colour
   on the author's Garden, publish `tests.clicker.main` in Home and send
   only its raw hash and the zip. On a separate clean, supported Apple silicon
   Mac, open the downloaded app, paste from the Mac clipboard, confirm Add,
   sign in through Home as a different ordinary user when needed, and click a
   rectangle. See the author's colour and the updated clicked line. Keep the
   exact hash, positive transfer counts, cold build evidence and interaction
   result. Disconnect the author, reboot the recipient offline and replay the
   pin. The friend should only need Finder and Home. Identify any release or
   account prerequisite still blocking this test in the PR.

Deliver raw hash paste first. The subsequent `garden.playbit.app/s#HASH`
handler can feed the same confirmation in a later change.
