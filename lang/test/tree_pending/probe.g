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
