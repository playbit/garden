-- expect: E021 escape:2 RootEscapes handle -> the result
-- expect: E022 early:3 Shrunk handle under child
-- expect: E022 moved:3 Shrunk handle under child

type Child = rec n int
type Document = rec child obj Child
persist doc Document
fn escape -> ref Child = { let handle = try openobj doc.child; objref handle }
fn early = {
  let handle = try openobj doc.child
  let child = objref handle
  drop handle
  child.n = 1
}

fn moved = {
  let handle = try openobj doc.child
  let child = objref handle
  let next = handle
  drop next
  child.n = 1
}
