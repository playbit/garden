persist count int in shared
persist values buffer int in shared

fn observe out wchan int, wait rchan int = {
  for request in wait {
    assert values.len == 1
    assert values[0] == count
    try send out count
  }
}
