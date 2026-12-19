-- run: document 1 13 17 91 42
-- run: document 2 14 17 91 42, on the next boot
type Document = rec name str, count int, second str
type Mode = enum Idle | Done value int
persist doc Document
persist samples slice i32
persist last Mode
-- A growing child can contain fixed records that aren't plain.
type Item = rec ok bool
type Doc = rec child obj buffer Item
persist book Doc

fn read -> Item = {
  let h = try openobj book.child
  (objref h)[0]
}

fn main = {
  if doc.count == 0 then {
    var items = buffer Item
    push items Item { true }
    newobj book.child items
    doc.second = "12345678901234567"
    doc.name = "a long string which is replaced"
    doc.name = "1234567890123"
    var values = arr 5 i32
    values[4] = 91
    samples = values
    last = Done { 42 }
  } else {
    assert doc.count == 1 && doc.name.len == 13
    doc.name = "12345678901234"
  }
  doc.count = doc.count + 1
  commit doc samples last book
  assert (read ()).ok
  let value = match last { Idle => 0; Done n => n }
  print "document " doc.count " " doc.name.len " " doc.second.len " " samples[4] " " value "\n"
  exit 0
}
