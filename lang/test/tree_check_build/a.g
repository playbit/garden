-- A function named main is held to what a build of it refuses, beyond
-- what lang check dir a.main says.

raw fn flush = asm "dsb ishst"

fn main = {
  flush ()
  exit 0
}
