-- hash_named_a with scene.Msg written as its structure, arr byte, and
-- Node's field as Next's: the text hashes differ, the code hashes and the
-- C are a's.

type Hello = rec kind u32, n i32;

fn hello out wchan arr byte, n i32 -> bool = send out (encode Hello { 1, n });

fn main = {
  let out, inbox = endpoint arr byte;
  let m = try memcreate 4096;
  try sendraw out (encode Hello { 2, 0 }) (Some m);
  try hello (clone out) 7;
  let msg = try recv inbox;
  if load u32 msg 0 == 1 then { let h = try decode Hello msg; exit (int h.n); };
  exit 0;
};

-- A list of messages, which main does not reach.
type Node = rec next opt link Node, m arr byte;
