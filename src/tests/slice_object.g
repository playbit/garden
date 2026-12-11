type Row = rec name str, scores slice i32

persist rows buffer Row

fn main = {
  if rows.len == 0 then {
    var scores = arr 5 i32
    scores[4] = 123456
    push rows Row { name = "Alexandra Richardson", scores = scores }
    let saved = rows[0].name
    rows[0].name = "Alexandra Richardson de Oliveira"
    assert saved[19] == 110
    rows[0].scores = scores[0..1]
    commit rows
    print "slice_object: replaced 20 name bytes and 20 score bytes\n"
  } else {
    assert rows.len == 1 && rows[0].name.len == 32
    assert rows[0].scores.len == 1
    print "slice_object: reopened " rows[0].name "\n"
  }
}
