-- expect: ok
-- build: E026 main:1 Stacks a value of Text has no stack
-- build: E026 main:2 Stacks a value of Text has no stack
-- build: E026 main:3 Stacks a value of Text has no stack
-- A value on its way to a packed field has no stack, whether it is made as
-- the record is or assigned to it after.
type Text = enum Words s arr byte | Blank
type Held = rec n int, text packed Text
fn main = {
  var h = Held { 1, Words { encode 5 } }
  h.text = Words { encode 7 }
  h.text = Blank
  print h.n "\n"
}
