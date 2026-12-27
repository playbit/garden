-- One table entry. For a pair the shell threads the private counts
-- through peer then endpoint and publishes neither until both finish.
type Release = rec
  bits u64, result u64, bytes u64, taken u64,
  kind u32, holds u32, peer_holds u32, live u32,
  low u32, made u32, owned u32, objects u32,
  queues u32, reserved u32, slots u32, depth u32

const MEMORY u32 = 1
const CHANNEL u32 = 2
const SPACE u32 = 3
const KEEP u64 = 1
const FREE u64 = 2

fn object_release x ref Release, index u32 = {
  if index >= x.made || x.kind < MEMORY || x.kind > SPACE then return
  let mask = (u64 1) << (u64 (index & 63))
  if x.bits & mask != 0 then return
  var result = KEEP
  if x.holds == 0 && (x.kind != CHANNEL || x.peer_holds == 0) then {
    if x.kind == CHANNEL && x.reserved != 0 then {
      x.slots = x.slots - x.depth
      if x.owned != 0 then x.queues = x.queues - 1
    }
    if x.owned != 0 then {
      if x.kind == MEMORY then x.bytes = x.bytes - x.taken
      x.objects = x.objects - 1
      if x.queues > x.objects then return
    }
    x.live = x.live - 1
    x.bits = x.bits | mask
    let word = index >> 6
    if word < x.low then x.low = word
    result = FREE
  }
  x.result = result
}
