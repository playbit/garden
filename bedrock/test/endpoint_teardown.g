-- One pop from the unheld stack. A previous pop may already have
-- freed this endpoint along with its peer. No entry is reused here.
type Teardown = rec
  work u64, action u64,
  made u32, index u32, kind u32, holds u32,
  peer u32, peer_kind u32, back u32, peer_holds u32,
  owner u32, peer_owner u32, senders u32, receivers u32,
  listed u32, queued u32

const CHANNEL u32 = 2
const KEEP u64 = 1
const FREE u64 = 2
const SKIP u64 = 3
const DONE u64 = 4

fn endpoint_teardown x ref Teardown = {
  if x.work > u64 x.made then return
  var action = DONE
  if x.work != 0 then {
    if x.index >= x.made then return
    action = SKIP
    if x.kind == CHANNEL && x.holds == 0 then {
      if x.peer >= x.made || x.peer == x.index || x.peer_kind != CHANNEL then return
      if x.back != x.index || x.peer_owner != x.owner then return
      action = KEEP
      if x.peer_holds == 0 then {
        if x.senders != 0 || x.receivers != 0 || x.listed != 0 || x.queued != 0 then return
        action = FREE
      }
    }
    x.work = x.work - 1
  }
  x.action = action
}
