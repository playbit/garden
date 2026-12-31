-- Say a word from the library and the line in the asset beside this file.

const LINE str = blob "./tests/greeting.txt"

fn main = {
  print (std.greeting.hello ()) ", " LINE
}
