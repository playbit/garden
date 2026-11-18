type Other = enum Zero | Two n bool

-- Two is t.Two here, another enum's: the arm has to say lib.Two.
fn near k lib.Kind -> int = match k {
  lib.One => 1
  Two n => n + 1
}
