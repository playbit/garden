-- run: last grant: 42
fn main input rchan sys.ap.Boot = {
  var packet = try recv input
  let grant = packet.vault
  let channelin = try grant
  print "last grant: " (try decode int (try recv channelin)) "\n"
}
