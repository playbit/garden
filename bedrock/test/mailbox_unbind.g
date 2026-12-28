-- Take one list off the stack, then release every copied hold in
-- binding order before looking at the next list.
type Unbind = rec
  phase u64, action u64,
  work u32, bound u32, count u32, payer u32,
  paid u32, queues u32, cursor u32, index u32,
  made u32, holds u32, senders u32, nested u32

const TABLE u64 = 0
const HOLD u64 = 1
const DONE u64 = 1
const DETACH u64 = 2
const REPAY u64 = 3
const READ u64 = 4
const SEND u64 = 5
const MEMORY u32 = 1
const CHANNEL u32 = 2
const SPACE u32 = 3
const BEDROCK u32 = 0xffffffff
const TABLES u32 = 96
const OBJECTS u32 = 60

fn mailbox_unbind x ref Unbind, kind u32 = {
  if x.work > TABLES then return
  var action = DONE
  if x.phase == TABLE then {
    if x.work != 0 then {
      if x.bound == 0 || x.bound > TABLES || x.count == 0 || x.count > OBJECTS then return
      action = DETACH
      if x.payer != BEDROCK then {
        x.paid = x.paid - x.count
        if x.paid < x.queues then return
        action = REPAY
      }
      x.work = x.work - 1
      x.phase = HOLD
      x.cursor = 0
    }
  } else if x.phase == HOLD then {
    if x.cursor >= x.count || x.count > OBJECTS || x.index >= x.made || x.holds == 0 then return
    if kind == CHANNEL then {
      if x.senders == 0 then return
      action = SEND
    } else {
      if kind != MEMORY && kind != SPACE || x.nested != 0 then return
      action = READ
    }
    x.cursor = x.cursor + 1
    if x.cursor == x.count then x.phase = TABLE
  } else return
  x.action = action
}
