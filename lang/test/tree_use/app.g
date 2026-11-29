fn calc s lib.fs.Shape -> int = {
  let x = lib.fs.scale 3
  use other lib.fs fs.extra
  let y = {
    var buf = arr fs.SIZE byte
    match s { fs.Circle r => r + buf.len; fs.Dot => extra.one () }
  }
  fs.scale (x + y)
  use lib
}

fn siblings -> int = {
  let x = { use lib.fs; fs.scale 3 }
  let y = { use other.fs; fs.scale 3 }
  x + y
}

fn main = exit (calc lib.fs.Dot + siblings ())

fn absolute lib int -> int = { use @lib.fs; fs.scale lib }

fn before -> int = { fs.SIZE; use lib.fs }
fn outside -> int = { { use lib.fs }; fs.SIZE }

fn draft = { use lib.fs; fs.absent.value (); fs.deep.Missing }

fn nested = {
  let n = {
    let x = lib.fs.scale 1 + lib.fs.scale 2 + lib.fs.scale 3
    lib.fs.scale x + lib.fs.scale x + lib.fs.scale x
  }
  n
}

fn together = {
  let x = lib.fs.scale 1 + lib.fs.scale 2 + lib.fs.scale 3
  let y = lib.math.one () + lib.math.one () + lib.math.one ()
  x + y + lib.fs.scale x + lib.math.one ()
}

fn capture fs int -> int = {
  let x = lib.fs.scale fs + lib.fs.scale fs + lib.fs.scale fs
  lib.fs.scale x + lib.fs.scale x + lib.fs.scale x
}

fn invoke f (fn -> int) -> int = f ()
fn callback -> int = { use lib.it; invoke { it.one () } }
fn inside -> int = invoke { use lib.it; it.one () }

fn separate -> int = {
  let x = { let fs = 1; fs }
  let y = {
    let n = lib.fs.scale 1 + lib.fs.scale 2 + lib.fs.scale 3
    lib.fs.scale n + lib.fs.scale n + lib.fs.scale n
  }
  x + y
}

fn branch -> int = {
  if false then { } else let fs = 1
  let y = {
    let n = lib.fs.scale 1 + lib.fs.scale 2 + lib.fs.scale 3
    lib.fs.scale n + lib.fs.scale n + lib.fs.scale n
  }
  y
}

fn initializer -> int = {
  let fs = {
    let n = lib.fs.scale 1 + lib.fs.scale 2 + lib.fs.scale 3
    lib.fs.scale n + lib.fs.scale n + lib.fs.scale n
  }
  fs
}
