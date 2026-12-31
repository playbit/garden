-- run: hello, a line from the asset
-- Say a word from the library and the line in the asset beside this file.

const LINE str = blob "./tests/greeting.txt"

fn main = {
  write (std.greeting.hello ())
  write ", "
  write LINE
}
