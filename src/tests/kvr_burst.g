-- Both writers see a burst of revisions of a tree unknown at the other end.
-- Drive the production hint and turn logic without reading
-- between revisions. At 56 bytes per CHANGED the burst exceeds both
-- the peer port and the link buffers. tests/kvr.py checks the last hints.
fn main startup cap Mailbox = {
  use sys.replicator
  let tx, rx = std.mailbox.split arr byte startup
  replicator.handles.peer = Some tx
  replicator.identity = std.instance.identity ()
  replicator.sayhello 1
  while !replicator.heard { replicator.feed (try recv rx) }
  replicator.stores[0].live = true
  replicator.stores[0].tree = true
  replicator.stores[0].id = replicator.identity
  for i in 1..150001 {
    store replicator.stores[0].root 0 i
    replicator.changed 0 false
    replicator.advance ()
    assert !replicator.failed
  }
  for chunk in rx {
    replicator.feed chunk
    assert !replicator.failed
  }
}
