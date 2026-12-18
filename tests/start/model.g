fn main inbox rchan std.start.Grants = {
  var grant = try recv inbox
  try send (try grant.vaultout) (encode (int 73))
}
