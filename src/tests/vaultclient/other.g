fn clipboard -> int = {
  if let _ = std.clipboard.open () then print "vault fixture also has clipboard\n"
  0
}

fn main = {
  let opened = go clipboard ()
  exercise 2
  let _ = await opened
}
