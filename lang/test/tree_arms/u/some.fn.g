-- A qualified Some is no opt constructor.
fn some o opt int -> int = match o { lib.Some v => v; None => 0; };
