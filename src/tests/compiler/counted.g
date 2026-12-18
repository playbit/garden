-- run: counted: 42
type Header = rec kind u32, value u32

fn main startup cap Mailbox = {
  use std.mailbox
  let tx, rx = mailbox.split Header startup
  var stream = rx
  assert !mailbox.padded stream 2 (u32 9)
  assert mailbox.padded stream 4 (u32 9)
  assert !mailbox.padded stream 4 (u32 8)
  assert mailbox.valid stream
  let first = try recv stream
  assert first.kind == 1 && first.value == 0
  let invalid = recv stream
  if invalid then panic "wrong length accepted"
  assert !mailbox.valid stream
  var memory = try memcreate 4096
  var output = tx
  assert mailbox.share output "ok" memory >= 0
  assert memsize memory == 4096
  let last = try recv stream
  assert last.kind == 9 && mailbox.valid stream
  print "counted: " last.value "\n"
}
