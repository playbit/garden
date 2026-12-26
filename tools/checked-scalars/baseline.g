fn perform source str, out ref buffer byte, service opt wchan Request -> int, int = {
  if service then panic "unexpected service"
  assert source.len >= 0 && out.len == 0
  return 0, 0
}
