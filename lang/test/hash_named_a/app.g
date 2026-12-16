-- hash_named_a and hash_named_b are one program but for scene.Msg, which b
-- writes as its structure, arr byte: their text hashes differ, their code
-- hashes and their C do not.

type Hello = rec kind u32, n i32

fn hello out wchan scene.Msg, n i32 -> bool = send out (encode Hello { 1, n })

fn main out wchan scene.Msg = {
  let _, inbox = channel arr byte
  let m = try memcreate 4096
  try sendraw out (encode Hello { 2, 0 }) (Some m)
  try hello (clone out) 7
  let msg = try recv inbox
  if load u32 msg 0 == 1 then {
    let h = try decode Hello msg
    exit (int h.n)
  }
  exit 0
}

-- A list of messages: a named type that a rec refers back to through a
-- link, which main does not reach.
type Next = opt link Node

type Node = rec next Next, m scene.Msg
