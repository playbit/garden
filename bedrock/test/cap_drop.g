-- Retire one reserved slot. The shell handles any receiver record and
-- the share chain. Write the old generation last to commit this copy.
type Drop = rec
  generation u64, retired u64,
  free u32, first u32, link u32, kind u32,
  holds u32, snapshots u32, senders u32, receivers u32,
  objects u32, charged u32, writers u32, closed u32

const MEMORY u32 = 1
const CHANNEL u32 = 2
const SPACE u32 = 3
const WRITE u32 = 2
const SEND u32 = 4
const RECV u32 = 8
const SNAPSHOT u32 = 64
const OPEN u32 = 0
const NO_SENDERS u32 = 1
const NO_RECEIVERS u32 = 2

fn cap_drop x ref Drop, index u32, rights u32, queues u32 = {
  if x.generation == 0 || index == 0 || index >= 65536 || x.free >= 65535 then return
  if x.charged != 0 then {
    if x.kind != SPACE || x.objects <= queues then return
    x.objects = x.objects - 1
    x.charged = 0
  }
  x.link = x.first
  x.first = index
  x.free = x.free + 1
  x.holds = x.holds - 1
  if x.kind == SPACE && rights & SNAPSHOT != 0 then x.snapshots = x.snapshots - 1
  if (x.kind == SPACE || x.kind == MEMORY) && rights & WRITE != 0 then x.writers = x.writers - 1
  if x.writers > x.holds then return
  var closed = OPEN
  if x.kind == CHANNEL then {
    if rights & SEND != 0 then {
      x.senders = x.senders - 1
      if x.senders == 0 then closed = NO_SENDERS
    }
    if rights & RECV != 0 then {
      x.receivers = x.receivers - 1
      if x.receivers == 0 then closed = closed | NO_RECEIVERS
    }
  }
  x.closed = closed
  let generation = x.generation
  x.generation = 0
  x.retired = generation
}
