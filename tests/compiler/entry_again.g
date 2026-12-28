-- run: main 0 0
-- run: main 1 0
-- run: end 1
-- run: began
-- run: service 5
-- run: end 0
-- A task that an initializer started can start the program's entry again.
global depth int
global service task int = spawn coro begin

fn begin -> int = {
  for i in 0..2 {
    let label = encode i
    let task = spawn coro main
    try await task
    assert label[0] == byte i
  }
  print "began\n"
  5
}
fn main = {
  let mine = depth
  let label = encode mine
  depth = depth + 1
  yield ()
  if mine == 2 then return
  print "main " mine " " (int label[0] - mine) "\n"
  if mine == 0 then print "service " (try await service) "\n"
  print "end " mine "\n"
}
