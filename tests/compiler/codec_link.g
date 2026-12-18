-- run: main:5 encode: a link in the value lands on no value of its type
-- run: (a fault record)
type Item = rec n int
type Rows = rec values buffer 3 Item, link_to opt link Item
fn main = {
  var r = Rows { }
  push r.values Item { 42 }
  r.link_to = ref r.values[0]
  trim r.values
  let _ = encode r
}
