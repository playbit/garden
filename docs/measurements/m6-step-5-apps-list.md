# 2026-11-09, M6 step 5, what the agent is told about apps

The same Claude Code run, asked to start an app with a GUI, wrote one in
C instead of picking an existing one, since the server's instructions
named `apps/<name>.c` and no app. Now `garden_apps` lists the apps and
the instructions say a new app is written in the app language.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups).

| Measure | Result |
|---|---|
| `garden_apps` through the server | 46 apps (36 in C, 10 in the language), one line each with the header's first sentence and the image's size, in 6.7 ms; `apps/clicker.c` reads "a client that takes input (docs/m5.md 6)", `apps/clicker.g` "the twin of apps/clicker.c (docs/m5.md 6), the second app in the language" |
| the headers whose first sentence runs past 240 characters (`apps/actors.g`, `apps/cogrow.g`, `apps/grow.g`, `apps/hello.g`, `apps/pingpong.g`, `apps/tree.g`) | cut at 240, mid-sentence |
