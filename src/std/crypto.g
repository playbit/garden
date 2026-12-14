-- Encrypt a 16-byte block with an expanded FIPS 197 encryption key.
-- A schedule other than 176 or 240 bytes or a wrong block size ends the cell.
fn aes rounds str, block str -> arr 16 byte

-- NIST SP 800-38D Algorithm 1, most significant word first.
fn ghashmul xhi u64, xlo u64, hhi u64, hlo u64 -> arr 2 u64
