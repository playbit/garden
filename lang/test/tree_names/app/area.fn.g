-- A qualified type, and arms that name another namespace's constructors.
fn area s lib.Shape -> int = match s { lib.Circle r => r * r * lib.FACTOR; lib.Dot => 0; };
