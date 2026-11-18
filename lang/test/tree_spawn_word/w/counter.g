-- w.counter: a function a spawn starts, which keeps a root: its cell is
-- named counter, the namespace's last word.

fn run = {
  count = count + 1
  commit count
}

persist count int
