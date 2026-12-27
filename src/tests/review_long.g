-- A review with one more join than a record can have, told by
-- tests.review_apart in a boot of its own: a pinned revision opens slower
-- the more saves a project has.

-- Main moves until the record has no room for another join. The first one
-- takes no room. Every other one is compared, and none of them asks. The
-- question that both sides' first change left can still be answered then, and
-- a new review takes in what Main has now.
fn long story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Fork 18 0 0
  review_apart.add story review_apart.Save 18 6 0
  review_apart.add story review_apart.Start 0 18 0
  for i in 0..sys.review.record.JOINS + 1 {
    review_apart.add story review_apart.Prepare 0 0 0
    review_apart.add story review_apart.Settle 0 0 0
    if i == sys.review.record.JOINS then review_apart.add story review_apart.Judge 0 1 0
    review_apart.add story review_apart.Save 0 (if i % 2 == 0 then 9 else 5) 0
  }
  review_apart.add story review_apart.Prepare 0 0 4
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Publish 0 0 2
  review_apart.add story review_apart.Choose 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Publish 0 0 3
  review_apart.add story review_apart.Start 0 4 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Publish 0 0 0
  review_apart.add story review_apart.Holds 0 1 0
}

fn main boots rchan sys.gateway.Boot = {
  var story = buffer review_apart.Line
  review_apart.add (ref story) review_apart.Seed 0 0 0
  review_apart.add (ref story) review_apart.Take 0 1 0
  long (ref story)
  review_apart.stage boots story
}
