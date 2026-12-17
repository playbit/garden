-- run: 32 12 20 21
type Shape = enum#u32 Rect#0x200 w int, h int | Point#1 x i32 | Dot#0
type Wrapper = rec id int, value packed Shape
type Text = enum Words bytes arr byte | Number n int
fn width w Wrapper -> int = (encode w).len
fn main = {
  let large = Wrapper { 1, Rect { 3, 4 } }
  let dot = Wrapper { 2, Dot }
  let point = Wrapper { 3, Point { 8 } }
  let text = Words { copy "abcde" }
  print (width large) " " (width dot) " " (width point) " " (encode text).len "\n"
  exit 0
}
