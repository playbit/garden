resource FIRST "first.png" = v1 "0000000000000000000000000000000000000000000000000000000000000000" 0

resource SECOND "second.png" = v1 "dd4c304ae960afd50c35cf308520987302c625931894eab912e44046f8dd1806" 7

fn parameter n int = { assert SECOND.len == n }

fn result -> int = SECOND.len

fn nobody

fn main = parameter 7
