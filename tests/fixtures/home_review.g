-- Launch the real Home with the project Weather, for tests/home-review.py.
-- Anna and Main changed the same number and the same note. Home gets the
-- project's root and does the rest. The other people here save on sessions
-- of their own: Anna goes on after her review began, and Main changes once
-- there is a branch called Cleo.
fn weather scale str, poll str, more str -> buffer byte = {
  use sys.review
  var out = buffer byte
  review.put (ref out) "-- What the sensor says, on the scale people chose.\nfn read -> int = 10\n\nconst SCALE int = "
  review.put (ref out) scale
  review.put (ref out) "\n\nconst POLL int = "
  review.put (ref out) poll
  review.put (ref out) "\n\nfn display -> int = read () * SCALE\n"
  review.put (ref out) more
  out
}

fn save root ref std.fs.Root, file int, scale str, poll str, more str, note str = {
  var s = home_views.on root file
  review_restart.save (ref s) "weather.g" (weather scale poll more)
  review_restart.save (ref s) "notes.txt" note
}

const TREND str = "\nfn trend -> int = 1\n"

-- A file that nobody changes and that makes the project larger than Home
-- can copy at once.
fn table -> buffer byte = {
  use sys.review
  var out = buffer byte
  for i in 0..300 {
    review.put (ref out) "-- "
    for _ in 0..40 { review.put (ref out) "wind and" }
    review.put (ref out) "\nfn row_"
    push out (byte (97 + i / 26))
    push out (byte (97 + i % 26))
    review.put (ref out) " -> int = 1\n\n"
  }
  out
}

type Person = rec root wchan std.fs.Attach, stage int, ready wchan bool

fn person start Person = {
  use std.fs
  var root = fs.Root { clone start.root }
  if start.stage == 0 then {
    let main = home_views.branch (ref root) "Main"
    save (ref root) main "1" "60" "" "Ask Ben\n"
    var s = home_views.on (ref root) main
    review_restart.save (ref s) "bindings" "G1\n"
    review_restart.save (ref s) "plan.txt" "Rain\n"
    review_restart.save (ref s) "table.g" (table ())
    let read, now = fs.revision (ref s)
    var c = fs_client.connected (ref root)
    assert read == fs.Ok && (sys.review.project.saved (ref c) "Anna" (fs.any ()) now).status == fs.Ok
    save (ref root) (home_views.branch (ref root) "Anna") "2" "60" TREND "Anna\n"
    var anna = home_views.on (ref root) (home_views.branch (ref root) "Anna")
    review_restart.save (ref anna) "plan.txt" "Rain, then sun\n"
    save (ref root) main "3" "30" "" "Ben\n"
  }
  try send start.ready true
  var later = start.stage == 0
  var moved = home_views.branch (ref root) "Cleo" != 0
  loop {
    std.time.sleep 500ms
    if later && home_views.branch (ref root) "reviews" != 0 then {
      later = false
      save (ref root) (home_views.branch (ref root) "Anna") "2" "60" "\nfn trend -> int = 2\n" "Anna\n"
      print "review: Anna saved again\n"
    }
    if !moved && home_views.branch (ref root) "Cleo" != 0 then {
      moved = true
      save (ref root) (home_views.branch (ref root) "Main") "3" "15" "" "Ben\n"
      print "review: Main changed\n"
    }
  }
}

fn main boot rchan std.gateway.Boot = {
  let tx, rx = channel std.fs.Attach 1
  let out, stages = channel int 1
  let service = try spawn prog home_views.project "project" home_views.Served { try decode arr 16 byte "home-review-main", rx, out }
  let stage = try recv stages
  let done, ready = channel bool 1
  let others = try spawn prog person Person { clone tx, stage, done }
  assert try recv ready
  assert sys.home.projects.supply "Weather" std.fs.Root { tx }
  sys.home.drawings.main boot
  drop service
  drop others
}
