-- The native call reads the mapped key after evaluating its block.
fn encrypt tx wchan cap Memory, m cap Memory = {
  let _ = std.crypto.aes (map slice byte m)[0..176] (if send tx (lend m) then "0123456789abcdef" else "fedcba9876543210")
}
