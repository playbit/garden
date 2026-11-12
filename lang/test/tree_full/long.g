-- Every reference written in full where a shorter form reads back: not
-- this file's canonical form, which the formatter gives.

fn long -> int = {
  let s = @lib.Circle { @lib.FACTOR };
  var buf = fix @N byte;
  buf[0] = 7;
  let y = match s { @lib.Circle r => r; @lib.Dot => 0; };
  @lib.scale (@helper ()) + @count.a + @lib.total.b + @long.typed s @Pair { 1, 2 } + y + int buf[0];
};

fn typed s @lib.Shape, p @Pair -> int = p.a;

-- A local named as the root's definition and one named as a namespace:
-- the two full names stay, since nothing shorter reads back.
fn hidden -> int = { let helper = 3; let lib = 4; helper + lib + @helper () + @lib.scale 1; };
