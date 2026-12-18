fn main data arr byte = {
  if data.len == 0 then exit 42
  assert data.len == 8 && try decode int data == 42
}
