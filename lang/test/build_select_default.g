-- expect: ok
-- build: E004 main:2 Limit more than 32 cases
-- A select waits on 32 channels, wherever its default stands.
fn main = {
  let s, r = channel int 1
  let n = select {
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    recv r _ => 1
    default => 0
    recv r _ => 1
  }
  print n
  drop s
}
