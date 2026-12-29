-- expect: ok
-- build: E004 main:2 Limit more than 32 cases
-- A select has room for 32 channel cases.
fn main = {
  let w, r = channel int 1
  let i = select {
    recv r _ => 0
    recv r _ => 1
    recv r _ => 2
    recv r _ => 3
    recv r _ => 4
    recv r _ => 5
    recv r _ => 6
    recv r _ => 7
    recv r _ => 8
    recv r _ => 9
    recv r _ => 10
    recv r _ => 11
    recv r _ => 12
    recv r _ => 13
    recv r _ => 14
    recv r _ => 15
    recv r _ => 16
    recv r _ => 17
    recv r _ => 18
    recv r _ => 19
    recv r _ => 20
    recv r _ => 21
    recv r _ => 22
    recv r _ => 23
    recv r _ => 24
    recv r _ => 25
    recv r _ => 26
    recv r _ => 27
    recv r _ => 28
    recv r _ => 29
    recv r _ => 30
    recv r _ => 31
    recv r _ => 32
  }
  drop w
  print i "\n"
}
