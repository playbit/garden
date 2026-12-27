-- The filesystem service with 16 of its 64 data stacks out of reach. Each
-- global here keeps one for the life of the cell. A session that finds no
-- stack ends the service, so tests/fs-wait.py fills every session of this
-- one: what passes here leaves the service in src/sys/fs.g that much room.
global s0 buffer byte

global s1 buffer byte
global s2 buffer byte
global s3 buffer byte
global s4 buffer byte
global s5 buffer byte
global s6 buffer byte
global s7 buffer byte
global s8 buffer byte
global s9 buffer byte
global s10 buffer byte
global s11 buffer byte
global s12 buffer byte
global s13 buffer byte
global s14 buffer byte
global s15 buffer byte

fn main boot rchan sys.fs.Mount = {
  push s0 0
  push s1 0
  push s2 0
  push s3 0
  push s4 0
  push s5 0
  push s6 0
  push s7 0
  push s8 0
  push s9 0
  push s10 0
  push s11 0
  push s12 0
  push s13 0
  push s14 0
  push s15 0
  sys.fs.main boot
}
