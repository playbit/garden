type Child = rec number int
type Document = rec cover obj Child, text obj Child, stage int

persist draft Document
persist saved Document
persist attempt int

-- The restart harness cuts power while both handles are still open.
fn main = {
  if draft.stage == 0 then {
    newobj draft.cover Child { 11 }
    newobj draft.text Child { 22 }
    draft.stage = 1
    commit draft
    print "objfields: created two children\n"
  } else if draft.stage == 1 then {
    let cover = try openobj draft.cover
    let text = try openobj draft.text
    assert (objref cover).number == 11
    assert (objref text).number == 22
    newobj draft.cover Child { 33 }
    if attempt == 0 then {
      attempt = 1
      commit attempt
      print "objfields: staged replacement, waiting before document commit\n"
    } else {
      moveobj draft.text saved.text
      draft.stage = 2
      commit draft saved
      assert (objref cover).number == 11
      print "objfields: old child survived restart, committed replacement and move\n"
    }
    let deadline = ticks () + 10 * hz ()
    while ticks () < deadline { }
    panic "restart harness did not stop the VM"
  } else {
    let cover = try openobj draft.cover
    if let unexpected = openobj draft.text then panic "move left two owners"
    let text = try openobj saved.text
    assert (objref cover).number == 33
    assert (objref text).number == 22
    print "objfields: reopened replacement and moved child\n"
  }
}
