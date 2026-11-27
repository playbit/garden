-- One byte above the entry limit, including the 24-byte padded schema.
type User = rec name str, age int, email str

persist user User

fn main = {
  var name = buffer byte
  for i in 0..1048432 { push name 65 }
  user.name = name
  user.email = ""
  commit user
  panic "oversized commit returned"
}
