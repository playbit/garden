-- Add fields to both the document and its cover. Its body keeps its id.
type Child = rec number int

type Cover = rec number int, edition int

type Document = rec
  cover obj Cover,
  text obj Child,
  stage int,
  edition int,
  chapters obj buffer int

persist draft Document
persist saved Document

fn main = {
  let cover = try openobj draft.cover
  let text = try openobj saved.text
  assert (objref cover).number == 33
  assert (objref cover).edition == saved.edition
  assert (objref text).number == 22 + saved.edition
  if saved.edition == 0 then {
    let value = objref text
    value.number = 23
    let title = objref cover
    title.edition = 1
    saved.edition = 1
    var empty = buffer int
    newobj draft.chapters empty
    let chapter = try openobj draft.chapters
    let numbers = objref chapter
    for i in 0..270000 { push numbers i }
    commit draft saved
    print "obj_fields: upgraded the document and edited its child\n"
  } else {
    let chapter = try openobj draft.chapters
    let numbers = objref chapter
    assert numbers.len == 270000
    assert numbers[269999] == 269999
    print "obj_fields: reopened upgraded document and edited child\n"
  }
}
