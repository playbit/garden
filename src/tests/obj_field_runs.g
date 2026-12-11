-- A growing document owns several growing children. A dropped handle
-- releases its mapping while the document transaction keeps dirty bytes.
type Slot = rec child obj buffer int

type Book = rec slots arr 34 Slot, notes obj opt buffer int, trail buffer int

persist book Book

fn main = {
  if book.trail.len == 0 then {
    var nums = buffer int
    push nums 17
    newobj book.notes nums
    for i in 0..34 { newobj book.slots[i].child nums }
    for i in 1..34 {
      let handle = try openobj book.slots[i].child
      let v = objref handle
      push v i
    }
    push book.trail 1
    commit book
    print "obj_fields: committed 34 growing children\n"
  } else {
    let first = try openobj book.slots[0].child
    let firstnums = objref first
    assert firstnums.len == 1 && firstnums[0] == 17
    let old = try openobj book.slots[33].child
    let oldnums = objref old
    assert oldnums[0] == 17 && oldnums[1] == 33
    var next = buffer int
    push next 19
    newobj book.slots[33].child next
    let newhandle = try openobj book.slots[33].child
    let newnums = objref newhandle
    assert newnums[0] == 19
    let option = try openobj book.notes
    if let numbers = copy objref option then { assert numbers[0] == 17 } else panic "empty notes"
    commit book
    assert oldnums[1] == 33
    print "obj_fields: replaced growing child while its old handle was open\n"
  }
}
