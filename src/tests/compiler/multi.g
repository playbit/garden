-- run: multi: ok

fn main = {
  let left, rx = channel arr 32 byte 1
  let right, other = channel arr 32 byte 1
  var hash = arr 32 byte
  hash[0] = 42
  select {
    send left hash ok => try ok
    send right hash _ => panic "second"
  }
  assert (try recv rx)[0] == 42
  drop right
  if let _ = recv other then panic "losing send"
  let deep, local = channel arr byte 17
  var extra = arr 5000 byte
  extra[4999] = 123
  select {
    send deep (copy extra[0..5000]) ok => try ok
    default => panic "deep queue"
  }
  select {
    recv local value => {
      let body = try value
      assert body.len == 5000 && body[4999] == 123
    }
    default => panic "deep selection"
  }
  print "multi: ok\n"
}
