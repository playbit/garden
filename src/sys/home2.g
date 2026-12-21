-- The rail uses the same live browsers, private files and clients as Drawings Home.
fn main boot rchan std.gateway.Boot = {
  home.rail.enabled = true
  home.drawings.main boot
}
