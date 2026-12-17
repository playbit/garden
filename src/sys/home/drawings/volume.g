-- Run the existing filesystem against this named program's private
-- record store. No invitation, network, vault or device grants.
type Start = rec
  root rchan std.fs.Attach,
  id arr 16 byte,
  first int,
  epoch std.fs.Epoch

fn main start Start = {
  var m = fs.Mount { root = clone start.root, filesystem = start.id, first = start.first, last = start.first + fs.tree.NODES - 1, epoch = start.epoch }
  fs.run m std.fs.Ok
}
