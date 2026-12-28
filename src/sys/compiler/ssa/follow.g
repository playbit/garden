-- Name in the last argument of a send the channel that the task receives
-- from next, so that both can share a doorbell (lang/native/coro.c,
-- transmit). Lowering leaves a zero there. A cell that sleeps in the send
-- must sleep where the receive would have. So nothing may come between an
-- accepted send and the receive that another cell can see, that can fault,
-- or that reads memory another cell can change. Both the checked stream and
-- the source tree end here, with loops and inlined calls already in place.
fn sends f ref Func, builtin ref arr input.BUILTINS int, clear int = {
  for id in 1..f.nv + 1 {
    let v = f.values[id]
    if v.op != CALL || v.c != builtin[input.SEND_WORD] && v.c != builtin[input.SEND_RECORD] && v.c != builtin[input.SEND_PACKED] && v.c != builtin[input.SEND_BYTES] then continue
    let next = receiver f builtin clear id
    if next != 0 then f.args[v.a + v.b - 1] = next
  }
}

const HOPS int = 8

-- The channel must be known at the send. One that is computed on the way
-- to the receive, or chosen where paths join, is not.
fn receiver f ref Func, builtin ref arr input.BUILTINS int, clear int, send int -> int = {
  var path = arr HOPS int
  var block = f.values[send].block
  var i = send + 1
  for hop in 0..HOPS {
    while i < f.blocks[block].end {
      let v = f.values[i]
      if v.op == CALL then {
        let h = f.args[v.a]
        if receiving builtin v.c then {
          let home = f.values[h].block
          for b in path[0..hop] { if home == b then return 0 }
          return if home == f.values[send].block && h > send then 0 else h
        }
        if v.c != clear || !framed f h then return 0
      } else if !quiet f v then return 0
      i = i + 1
    }
    let b = f.blocks[block]
    if b.term != JUMP && (b.term != BRANCH || b.ctrl != send) then return 0
    block = b.yes
    path[hop] = block
    i = f.blocks[block].first
  }
  0
}

fn receiving builtin ref arr input.BUILTINS int, symbol int -> bool = {
  for id in input.RECV_RECORD..input.RECV_BYTES + 1 {
    if (id == input.RECV_RECORD || id == input.RECV_FLAT || id == input.RECV_TYPED || id == input.RECV_BYTES) && symbol == builtin[id] then return true
  }
  symbol == builtin[input.RECV_WORD] || symbol == builtin[input.RECV_PACKED] || symbol == builtin[input.RECV_ARRAY]
}

-- Storage of the function itself, which no other cell can reach.
fn framed f ref Func, address int -> bool = {
  var id = address
  while f.values[id].op == OFFSET { id = f.values[id].a }
  f.values[id].op == FRAME
}

fn quiet f ref Func, v Value -> bool = {
  let k = v.op
  if k == READ || k == UPDATE then return framed f v.a
  k == CONST || k == PHI || k >= EQ && k <= GE || k == ADD || k == DATA || k == MEMRESULT || k >= EXTEND && k <= OFFSET
}
