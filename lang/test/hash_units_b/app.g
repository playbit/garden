-- hash_units_a with every unit written as the number it folds to and Time
-- as its structure, int: the text hashes differ, the code hashes and the C
-- are a's.

fn wait t int -> int = (t + 2500000) / 1000

fn main = { exit (wait 5000000 + wait 5000000) }
