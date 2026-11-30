-- A unit is found after a number and nowhere else, so it hides nothing:
-- byte is this namespace's unit, and still the type and the conversion.
const byte int = 8

-- tick is this namespace's unit after a number, and a's function before
-- its argument.
const tick int = 1

fn packed -> int = {
  var xs = arr 2 byte
  xs[0] = byte 3
  int xs[0] + 2byte / 1byte + tick 4 + 3tick
}

-- Each tick where the other belongs, which the checker refuses: the short
-- form keeps the words that say which was written.
fn wrong -> int = 2@a.tick + @a.d.tick 4
