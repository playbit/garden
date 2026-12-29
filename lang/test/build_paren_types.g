-- expect: ok
-- run: sent 1 one 2 two
-- run: task 3 0
-- run: kept 1 a 2 b
-- run: read 4 four
-- run: generic 5 9
-- run: global 0
-- A type in parentheses among a builtin's arguments (lang.md 2,
-- "Definitions") is no value, whatever its size: no value of it stands
-- there, so it needs no stack.
type Pair A B = rec a A, b B
type Box T = rec n int, v T
type Hold T = rec n int, t opt task T

global empty int = {
  let xs = buffer (Pair int str)
  xs.len
}

fn sent = {
  let w, r = channel (Pair int str) 4
  let _ = send w (Pair { 1, "one" })
  let _ = send w (Pair { 2, "two" })
  drop w
  print "sent"
  for p in r { print " " p.a " " p.b }
  print "\n"
}

fn held = {
  let w, r = channel (Hold (Box str)) 4
  let _ = send w (Hold { 3, None })
  drop w
  let xs = buffer (Hold (Pair int str))
  if let h = recv r then print "task " h.n " " xs.len "\n"
}

fn kept = {
  var xs = buffer (Box str)
  push xs (Box { 1, "a" })
  push xs (Box { 2, "b" })
  print "kept"
  for x in xs { print " " x.n " " x.v }
  print "\n"
}

fn read = {
  let bytes = encode (Box { 4, "four" })
  if let x = decode (Box str) bytes then print "read " x.n " " x.v "\n"
}

fn pipe x T -> int = {
  let w, r = channel (Box T) 1
  let _ = send w (Box { 5, x })
  drop w
  if let b = recv r then b.n else 0
}

fn parted port opt cap Mailbox = {
  if let m = port then {
    let _, _ = std.mailbox.split (Box str) m
  }
}

fn main = {
  sent ()
  held ()
  kept ()
  read ()
  print "generic " (pipe (encode 7)) " " (pipe 8 + 4) "\n"
  print "global " empty "\n"
  parted None
}
