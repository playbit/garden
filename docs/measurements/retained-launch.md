# 2026-12-17, Home drawings, launch time and source walks

[Home walkthrough](../../tests/home-drawings.py) on Garden ceb5db23,
Apple M5 Max, macOS 27.2, 16 KiB host pages. Virtualization.framework,
no nesting, four vCPUs, 2 GiB, Linux 7.3.3, 4 KiB guest pages, EL0 cells.
The guest had no network device.

## Which boot can build?

Removing only Sketch from the boot line on efa29767 left Cypress Cove
saved but unavailable. Retrying and restarting both failed with the
on-demand pin present, no build port and zero compiler jobs. Even the
volume's `prog0` excludes the line from the [runner's compiler
boots](../../host/macos/compilerboot.swift#L21). On a catalog miss
[Bedrock](../../bedrock/main.c#L2214) then refuses the request before
it reaches init.

Remove both preloads on the normal boot. Home still starts
[the same volume](../../src/sys/home/drawings.g#L19) as `files` under
the same launcher label. The gateway can answer before that child
exists. Polling the scene immediately timed out during a cold volume
build. The walkthrough waits for the child's start in the console,
then checks the drawing list. Only the separate seed and declaration
probe boots need their test binaries supplied.

## From opening a file to its first scene

Use a fresh disk per run. Install both probe closures, import the
drawing source and advance main to a comment-only edit before creation.
Create Cypress Cove, draw, close and reopen it five times, closing
between samples. Change Sketch's title on main and restart on the same
disk. For timing, open the saved file directly before dropping its pin.
Compare the saved canvas on every reopen. The regular walkthrough also
tests refusal after a drop and restores the pin by creating Autumn.

In a disposable build, read the guest clock when [Home accepts the
action](../../src/sys/home/files.g#L67), when the view is handed off
and when the [scene host](../../src/std/scene/host.g#L565) accepts
the new client's first `MsgPresent`. The last interval includes creation
for New Drawing. It ends before GPU composition. Count compiler requests
in the guest console. Trace successful `share_walk` calls and time
`find_build`, counting candidates and code hashes in `run_find_program`.

One cold and one offline restart sample per key policy. Warm times are
medians of five reopens with the range in parentheses. Volume time
runs from the host boot command to observing the named child at
100 ms polling intervals. The two runs show compiler variability,
so compare the job counts when evaluating the key policy.

| Interval | Profile, persistent key | Named disk, volatile key |
|---|---:|---:|
| Cold boot to volume | 26.14 s | 47.06 s |
| New Drawing to first presentation | 13.03 s | 13.80 s |
| Warm pinned query | 42.35 ms (40.37–46.76) | 46.94 ms (37.24–49.96) |
| Warm spawn | 3.18 ms (3.02–4.49) | 3.11 ms (2.84–3.42) |
| Warm reopen to first presentation | 60.60 ms (56.61–61.15) | 59.69 ms (48.94–61.65) |
| Restart to volume | 0.60 s | 23.37 s |
| First reopen after restart to first presentation | 68.17 ms | 7.28 s |
| Compiler jobs, cold / five reopens / restart | 2 / 0 / 0 | 2 / 0 / 2 |

The cold compiler round trips for volume and Sketch were 24.94 s and
12.73 s on the profile, 45.78 s and 13.43 s on the named disk.
After restarting the named disk the compiler took 22.29 s and 7.14 s.
Searching for Sketch before compilation took 59.5 ms and 83.6 ms
cold, 54.5 ms on restart.

## What Source and init do

* **Volume.** Home spawns by code hash. On a miss,
  [Source](../../apps/source.c#L611) walks both installed probe closures
  and hashes a candidate in each. It then examines 504 candidates and
  hashes 416 in the 7,205 definitions on main to find the volume.
* **Create.** Home uses the source identity compiled into it by
  `sourceof`. Five full walks of Sketch each visit 1,600 objects
  (551,993 encoded bytes). The first two come from [retaining the
  default](../../lang/share.c#L468) and [refreshing asset
  holds](../../apps/source_assets.h#L236). The refresh walks both
  probes too. Home checks the pinned opener before [creating the
  file](../../src/sys/home/drawings.g#L324) and again for the
  [selected entry](../../src/sys/home/drawings.g#L239). Each check
  resolves the argument by name and compares its declaration hash
  with Home's `OpenFile`.
* **Cold spawn.** The fifth walk happens because the ordinary miss
  carries the code hash P and structural boot type. Init asks Source
  to build by P alone. Source walks and searches both probes again,
  then examines 16 candidates and hashes 14 among Sketch's 989
  definitions. It finds Sketch before reaching main. Init stores the
  verified build and publishes it to Bedrock.
* **Reopen.** Each fresh owner still costs one [pinned
  query](../../apps/source.c#L1953) and one Sketch walk. The Bedrock
  catalog answers the spawn locally. There is no init lookup or
  compiler job. An alias of a live target can reuse the existing view.
* **Restart.** Source reads Sketch to restore the on-demand pin and
  walks it separately to refresh asset holds. Opening checks the pin
  and walks Sketch again. Init can authenticate the stored bindings
  for P and the active toolchain T with a persistent profile key.
  It republishes both executables into the empty catalog. With a
  [fresh key](../../host/macos/compilerboot.swift#L65) both bindings
  miss even though the bytes are still on disk. The volume search
  now also examines 62 candidates and hashes 49 in retained Sketch
  before main. The Sketch search
  finds the saved opener despite the code edit on main.
