fn perform source str, out ref buffer byte, service opt wchan Request -> int, int = {
  let tx = try service
  let reply, result = channel Result
  try send tx Request { freeze source, source.len, 0, reply }
  let received = try recv result
  let data = map slice byte received.memory
  assert received.size >= 0 && received.size <= data.len
  for i in 0..received.size { push out data[i] }
  return received.status, received.ticks
}
