-- run: 3 long, 1 is abc 4, 2 is a text past fifteen bytes 7
-- run: through a reference 25 7, beside another 5 3
-- An array whose elements hold strings can be read, measured and
-- assigned where a reference to it is taken.
-- The checked exporter copies the element of `(ref list)[i].s = v` before
-- the store, so only a program built from source runs this.
type Text = rec s str, n int
type Texts = rec list arr 3 Text, n int
global count int
fn length p ref Texts, i int -> int = (ref p.list)[i].s.len
fn number p ref Texts, i int -> int = (ref p.list)[i].n
fn next -> int = {
  count = count + 1
  count + 2
}
fn main = {
  var texts = Texts { }
  (ref texts.list)[1].s = "abc"
  (ref texts.list)[1].n = 4
  (ref texts.list)[2] = Text { "a text past fifteen bytes", 7 }
  print (ref texts.list).len " long, 1 is " texts.list[1].s " " texts.list[1].n
  print ", 2 is " (ref texts.list)[2].s " " (ref texts.list)[2].n "\n"
  print "through a reference " (length (ref texts) 2) " " (number (ref texts) 2)
  let whole, three = { ref texts, next () }
  (ref whole.list)[0].n = 5
  print ", beside another " texts.list[0].n " " three "\n"
}
