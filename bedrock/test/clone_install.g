-- One private copy of the reserved head and the counts this clone can
-- change. Only a positive handle publishes a complete result to the shell.
type Install = rec
  generation u64, handle u64,
  free u32, first u32, link u32, kind u32,
  holds u32, snapshots u32, senders u32, receivers u32,
  objects u32, charged u32, object u32, rights u32

const LAST u64 = 0x7fffffffffff
const CHANNEL u32 = 2
const SPACE u32 = 3
const SEND u32 = 4
const RECV u32 = 8
const SNAPSHOT u32 = 64

fn clone_install x ref Install, object u32, rights u32 = {
  if x.generation == 0 || x.generation > LAST || x.first == 0 || x.first >= 65536 then return
  if x.free == 0 || (x.free == 1) != (x.link == 0) || rights == 0 then return
  let handle = (x.generation << 16) | u64 x.first
  x.generation = if x.generation == LAST then 1 else x.generation + 1
  x.first = x.link
  x.free = x.free - 1
  x.object = object
  x.rights = rights
  x.holds = x.holds + 1
  if x.kind == SPACE then {
    if rights & SNAPSHOT != 0 then x.snapshots = x.snapshots + 1
    x.objects = x.objects + 1
    x.charged = 1
  } else if x.kind == CHANNEL then {
    if rights & SEND != 0 then x.senders = x.senders + 1
    if rights & RECV != 0 then x.receivers = x.receivers + 1
  }
  x.handle = handle
}
