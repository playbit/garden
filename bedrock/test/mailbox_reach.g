-- The shell supplies a table row or the next queued attachment. Only
-- the reached prefix of the discovery list can supply another queue.
type Reach = rec
  remaining u64, action u64,
  top u32, phase u32, row u32, found u32,
  lost u32, message u32, grant u32, queued u32,
  ncaps u32, kind u32, seen u32, rights u32,
  receivers u32, dormant u32, listed u32, discarded u32

const ROOTS u32 = 0
const WALK u32 = 1
const SWEEP u32 = 2
const CHANNEL u32 = 2
const RECV u32 = 8
const NEXT u64 = 1
const MARK u64 = 2
const REPORT u64 = 3
const DONE u64 = 4

fn mailbox_reach x ref Reach = {
  if x.remaining == 0 || x.row > x.top || x.found > x.top || x.lost > x.top then return
  x.remaining = x.remaining - 1
  var action = NEXT
  var mark = false
  if x.phase == ROOTS then {
    if x.row == x.top then {
      x.phase = WALK
      x.row = 0
    } else {
      mark = x.kind == CHANNEL && (x.listed != 0 || x.dormant != 0)
      x.row = x.row + 1
    }
  } else if x.phase == WALK then {
    if x.row > x.found then return
    if x.row == x.found then {
      x.phase = SWEEP
      x.row = 0
    } else if x.queued > 16 || x.message > x.queued then return
    else if x.message == x.queued then {
      x.row = x.row + 1
      x.message = 0
    } else if x.ncaps > 8 || x.grant > x.ncaps then return
    else if x.grant == x.ncaps then {
      x.message = x.message + 1
      x.grant = 0
    } else {
      if x.kind == 0 then return
      mark = x.kind == CHANNEL && x.rights & RECV != 0
      x.grant = x.grant + 1
    }
  } else if x.phase == SWEEP then {
    if x.row == x.top then action = DONE
    else {
      if x.kind == CHANNEL && x.receivers != 0 && x.discarded == 0 && x.seen == 0 then {
        if x.lost == x.top then return
        x.lost = x.lost + 1
        action = REPORT
      }
      x.row = x.row + 1
    }
  } else return
  if mark && x.seen == 0 then {
    if x.found == x.top then return
    x.found = x.found + 1
    action = MARK
  }
  x.action = action
}
