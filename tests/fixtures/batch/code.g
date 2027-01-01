-- batch.code: a test that says what is wrong and exits with 3.
-- run: code: 2 + 2 is 4
fn main = {
  print "code: 2 + 2 is " (2 + 3) "\n"
  exit 3
}
