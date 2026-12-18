type Reply T = rec target opt T
fn prog = { }
fn main = {
  let tx, rx = channel cap prog int 3
  drop tx
  drop rx
  let out, inbox = channel (Reply (cap prog int)) 2
  drop out
  drop inbox
}
