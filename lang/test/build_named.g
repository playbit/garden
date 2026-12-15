-- expect: same
-- Named types (lang.md 2, "Definitions"): a name for a type that is not a
-- rec or an enum. The boot channel of a C peer's messages under a name, as
-- a compositor's client has it: bytes go out as a Msg and a Msg is read as
-- bytes, since a value fits across the name at the top, and the C is
-- arr byte's. A named number is one to its operators, a named opt narrows
-- as an opt, a named type may hold one a rec refers back to through a
-- link, and a generic function takes a Msg as any type.
type Msg = arr byte
type Hello = rec kind u32, n i32, ok bool
type Count = int
const LIMIT Count = 3 * 4
type Maybe = opt Count
type Next = opt link Node
type Node = rec next Next, n Count
fn same x T -> T = x
fn hello out wchan Msg, n Count -> bool = send out (encode Hello { 1, i32 (int n), true })
fn half n Count -> Maybe = if n > LIMIT then None else Some (n / 2)
fn main incoming cap Mailbox = {
  let out, inbox = std.mailbox.split Msg incoming
  let m = try memcreate 4096
  try sendraw out (encode Hello { 2, -1, false }) (Some m)
  try send out (encode Hello { 3, 0, true })
  try hello (clone out) (LIMIT + 1)
  if let h = half 8 then print h "\n"
  let first = same (try recv inbox)
  print (load u32 first 0) " " first.len "\n"
  for msg in inbox {
    let kind = load u32 msg 0
    if kind == 1 then {
      let h = try decode Hello msg
      print h.n " " h.ok "\n"
    } else break
  }
  exit 0
}
