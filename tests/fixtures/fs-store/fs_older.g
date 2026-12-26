-- A project as it was mounted before every project had Main, for tests of
-- stored disks. It saves the plain GRDNFIL7 and GRDNFIL8 records that the
-- service still reads. Call it after a mount of a disk that has only those.
fn older = {
  use sys.fs
  var groups = 0
  var facts = 0
  for g in fs.publication.groups {
    if fs.collection.catalogued g.edit.stamp then break
    groups = groups + 1
    facts = facts + g.count
  }
  fs.collection.retract groups facts
  for i in 0..fs.history.len { fs.history[i].branch = 0 }
  fs.collection.active = false
  fs.views.remount ()
}
