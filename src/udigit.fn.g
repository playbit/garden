-- A u64 digit is not an int, so it is matched rather than indexed.
fn udigit d u64 -> byte = if d == 0 then 48 else if d == 1 then 49 else if d == 2 then 50 else if d == 3 then 51 else if d == 4 then 52 else if d == 5 then 53 else if d == 6 then 54 else if d == 7 then 55 else if d == 8 then 56 else 57;
