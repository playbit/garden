-- What an E007 waits for (lang.md 5): pending where a definition of probe,
-- or of a namespace under it, can still supply the name; final otherwise.

fn bare -> int = nope

fn child -> int = sub.nope

fn full -> int = @probe.nope

fn deeper -> int = probe.sub.deeper.x

fn alias -> int = {
  use probe.sub
  sub.gone
}

fn sibling -> int = other.nope

fn space -> int = sub

fn param -> int = it

fn fullnew -> int = @newtop.x

fn fulltype x @newtop.Item -> int = 1

fn maker -> int = 1

fn deftype x maker.T -> int = 1

fn defuse -> int = {
  use maker.zz
  1
}

fn localuse -> int = {
  let y = 1
  use y
  y
}

fn typelocal sub int, v sub.T -> int = sub

fn newlocal yy int, v yy.T -> int = yy

fn unitlocal -> int = {
  let sub = 1
  let a = 12sub.ms
  sub + a
}

fn midtype v probe.sub.one.T -> int = 1

fn usedef -> int = {
  use probe.sub.one
  1
}

fn take x int -> int = x

fn slotuse -> int = take {
  use it
  1
}

const ms int = 1000

fn unitq v ms.T -> int = 1

fn unitfull v probe.ms.T -> int = 1

fn usems -> int = {
  use ms
  1
}

fn nsval -> int = probe.sub
