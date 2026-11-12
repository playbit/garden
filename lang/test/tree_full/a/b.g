-- Under a: the root's helper and the namespace lib have no short form
-- here, so the file has them in full. Everything else is as short as it
-- reads back.

fn main = {
  let x = @lib.scale (@helper ()) + helper () + count.a + @lib.total.b;
  let s = @lib.Circle { @lib.FACTOR };
  var buf = fix N byte;
  buf[0] = 7;
  let y = match s { @lib.Circle r => r; @lib.Dot => 0; };
  exit (x + y + typed s Pair { 1, 2 } + int buf[0]);
};

fn typed s @lib.Shape, p Pair -> int = p.a;
