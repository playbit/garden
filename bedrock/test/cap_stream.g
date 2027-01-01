-- One step over a private list of CAP_CLONE and CAP_DROP submissions.
-- A nonzero source names an earlier result by its one-based position.
-- Fetch it before advancing. The shell supplies the value in handle.
type Stream = rec
  handle u64, action u64,
  count u32, next u32, op u32, source u32

const LIMIT u32 = 64
const CLONE u32 = 26
const DROP u32 = 10
const DONE u64 = 1
const FETCH u64 = 2
const INVALID u64 = 3
const RUN_CLONE u64 = 4
const RUN_DROP u64 = 5

fn cap_stream x ref Stream, loaded u32 = {
  if x.count > LIMIT || x.next > x.count then return
  if x.next == x.count then {
    if loaded == 0 then x.action = DONE
    return
  }
  if loaded != 0 && (loaded != x.source || loaded > x.next) then return
  var action = INVALID
  if x.op == CLONE || x.op == DROP then {
    if x.source != 0 && x.source <= x.next && loaded == 0 && x.handle == 0 then {
      x.action = FETCH
      return
    }
    if x.source == 0 || (loaded != 0 && x.handle != 0 && x.handle <= 0x7fffffffffffffff) then {
      action = if x.op == CLONE then RUN_CLONE else RUN_DROP
    }
  }
  x.next = x.next + 1
  x.action = action
}
