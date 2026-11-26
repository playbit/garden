-- Open converts the moved cover. Committing just its destination must fail.
type Child = rec number int

type Cover = rec number int, edition int
type Document = rec cover obj Cover, text obj Child, stage int

persist draft Document
persist saved Document
persist probe int

fn main = {
  if probe == 0 then {
    probe = 1
    commit probe
    let first = try openobj draft.cover
    let second = try openobj draft.cover
    print (objref first).number (objref second).number
    panic "opened two writable handles to the same child"
  }
  moveobj draft.cover saved.cover
  let cover = try openobj saved.cover
  assert (objref cover).number == 33
  commit saved
  panic "published one side of a move"
}
