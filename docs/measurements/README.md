# Measurements

## Current numbers

Browse [current results by benchmark](current/) or search with
`rg -i 'two-cell' docs/measurements/current`. Each summary links to the
entries with the workload, configuration, spread and comparison builds.
See [tests/hello](current/hello.md) for synchronous and batched NOP timings.

The Mac results use EL0 cells. Earlier nested-KVM runs in this directory
describe a different backend. The [Raspberry Pi 5 run](pi5-hello.md) uses
EL0 cells on hardware.

## Finding an entry

The headings of the entries are the index. From the repository root,
list them all with

```sh
rg -m1 --max-depth 1 --sort path '^# ' docs/measurements
```

Search the text by benchmark, symbol or title, for example
`rg -il 'tests/kvbench' docs/measurements`. Read only the cited entry.

## The usual machine

Use the setup for the date of the run and the overrides in its entry.

### November 2026 Mac setups

The linked setups use an Apple M5 Max (Mac17,7, 18 logical CPUs),
macOS 27.2 and 16 KiB Mac pages. **M5 Max host** identifies the machine
alone. **Garden VM** adds Virtualization.framework, Garden Linux 7.3.3
with `linux/garden.config`, 4 KiB Linux pages, four vCPUs and 2,048 MiB
by default.
**Nested KVM** ran a VM per cell inside that guest. **EL0** ran cells as
Linux processes with nesting disabled. Each entry gives its overrides,
including guest RAM, disk mode and kernel variants. The earlier notes
call the Linux page size the “host page size” because Linux hosted KVM.
In those entries a cell’s “image” is its binary (`SYS_IMAGE_RAM` became
`SYS_BINARY_RAM`).

## Adding an entry

- For ring, doorbell, scheduling, fault or mapping changes, run
  `./run.sh _build/tests/hello.bin` before and after. Hello times one
  million synchronous NOPs and one million batched NOPs (1,000 per
  doorbell) and cross-checks the cell counter against Bedrock's monotonic clock.
- Alternate the two builds in one sitting. Record machine, kernel, page
  sizes and nesting, or cite the usual machine and list differences.
  Include the workload, sample count, units, spread and incomplete runs.
- Write a new `docs/measurements/<change>.md` headed
  `# YYYY-MM-DD, change, quantity`. Leave merged entries intact. Put
  behavioral transcripts and suite output in the PR.
- Update `current/<benchmark>.md` for each affected benchmark. Reuse
  its filename across runs. For a new benchmark, choose a stable name
  such as `quic-upload.md`. Give the quantity and configuration in the
  heading, summarize the result with units, and link to the entry with
  `[date, change](../<change>.md)`.
- Do not list entries in this README. Changes made side by side would
  conflict there, and the heading already puts the entry in the index.
