-- One local client of the session dispatcher. No host pasteboard.
fn main port std.clipboard.Link = {
  sys.clipboard.liveports[1].tx = Some (clone port.out)
  for p in port.inbox { sys.clipboard.handle (ref sys.clipboard.liveports) 1 p }
}
