-- expect: ok
-- run: slicevalues: record elements, option assignment and select passed
type Item = rec ok bool, num int
type Items = rec values slice Item
type Text = rec text str
type TextRef = rec target ref Text
fn borrowtext t ref Text -> str = (TextRef { target = t }).target.text
fn response -> Text = Text { text = "a result from the task" }
fn checkboth a str, b str = {
  assert a.len == 21 && a[0] == 102
  assert b.len == 22 && b[0] == 115
}
fn main = {
  let wire = encode Items { }
  let empty = try decode Items wire
  assert empty.values.len == 0
  let tx, rx = channel Text 2
  try send tx Text { text = "a queued long string" }
  var value = Some Text { }
  value = try recv rx
  if let v = value then {
    assert v.text.len == 20 && v.text[0] == 97
  } else panic "missing receive result"
  let task = spawn coro response
  value = try await task
  if let v = value then {
    assert v.text.len == 22 && v.text[21] == 107
  } else panic "missing await result"
  let fallback = select { recv rx v => (try v); default => Text { text = "default" } }
  assert fallback.text.len == 7
  try send tx Text { text = "a second queued long string" }
  let picked = select { recv rx v => (try v); default => fallback }
  assert picked.text.len == 27 && picked.text[2] == 115
  var owner = response ()
  let borrowed = borrowtext owner
  assert borrowed.len == 22 && borrowed[21] == 107
  try send tx Text { text = "first temporary value" }
  try send tx Text { text = "second temporary value" }
  checkboth (try recv rx).text (try recv rx).text
  print "slicevalues: record elements, option assignment and select passed\n"
}
