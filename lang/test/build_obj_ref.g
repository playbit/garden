-- expect: ok
type Slot = rec child obj int
type Doc = rec slot Slot, links buffer 2 link Slot
persist doc Doc
fn main = {
  if doc.links.len > 0 then {
    let _ = openobj (ref doc.links[0]).child
  }
}
