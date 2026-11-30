-- A program written with units. hash_units_b is its twin written with the
-- numbers the units fold to: the texts differ, the code hashes and the C
-- are one.

type Time = int

const us Time = 1000
const ms Time = 1000us

fn wait t Time -> int = (t + 2.5ms) / 1us

fn main = { exit (wait 5ms + wait 5000us) }
