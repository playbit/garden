-- run: 0 256 4294967295
-- run: -1 4294967295 255 -56789
-- Declaration order differs from numeric tag order. The payload needs
-- eight-byte alignment even when selecting a one-byte alternative.
type Op = enum#u32 Load#0x100 addr u32 | Halt#0 | Jump#0xFFFFFFFF to byte | Wide#1 n int

fn payload op Op -> int = match op {
  Halt => -1
  Jump n => int n
  Load n => int n
  Wide n => n
}

fn main = {
  let a = Load { 4294967295 }
  let b = Jump { 255 }
  print (u32 Halt) " " (u32 a) " " (u32 b) "\n"
  print (payload Halt) " " (payload a) " " (payload b) " " (payload (Wide { -56789 })) "\n"
  exit 0
}
