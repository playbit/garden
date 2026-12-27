-- More of what can go wrong in a review: what only a join still knows, and
-- what other people do at the same time. tests.review_apart tells it.

-- Main takes back what it added, which leaves Main and the other branch as
-- they were before either changed it. A person who worked from the old text
-- keeps a definition and a note that Main no longer has. Only the join knows,
-- and it asks no more once Main has the definition again.
fn undone story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Save 0 2 0
  review_apart.add story review_apart.Fork 15 0 0
  review_apart.add story review_apart.Save 15 19 0
  review_apart.add story review_apart.Start 0 15 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Save 0 22 0
  review_apart.add story review_apart.Remove 0 2 0
  review_apart.add story review_apart.Save 4 21 0
  review_apart.add story review_apart.Save 4 16 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 2 0
  review_apart.add story review_apart.Publish 0 0 2
  review_apart.add story review_apart.Save 4 22 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Remove 4 2 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Holds 4 1 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Save 4 22 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Answer 0 0 0
  review_apart.add story review_apart.Publish 0 0 0
}

-- A person saves the text they had open while a plan takes Main's change in.
-- They never touched what Main took away, and it is back all the same.
fn stale story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Fork 16 0 0
  review_apart.add story review_apart.Save 16 2 0
  review_apart.add story review_apart.Start 0 16 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Save 0 22 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Save 4 5 0
  review_apart.add story review_apart.Settle 0 0 3
  review_apart.add story review_apart.Where 0 3 0
  review_apart.add story review_apart.Save 4 5 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Publish 0 0 2
  review_apart.add story review_apart.Answer 0 0 0
  review_apart.add story review_apart.Publish 0 0 0
}

-- Main and a person each give a definition another name. The candidate has
-- both until the person takes theirs away.
fn rivals story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Fork 17 0 0
  review_apart.add story review_apart.Save 17 16 0
  review_apart.add story review_apart.Start 0 17 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Save 0 23 0
  review_apart.add story review_apart.Save 4 24 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Holds 4 5 0
  review_apart.add story review_apart.Holds 4 24 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Save 4 23 0
  review_apart.add story review_apart.Judge 0 0 0
}

-- Two computers write the same bytes, which is one text. When they differ,
-- the candidate has the two versions, also while Main moves.
fn twice story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Fork 19 4 0
  review_apart.add story review_apart.Save 19 5 0
  review_apart.add story review_apart.Save 4 5 0
  review_apart.add story review_apart.Take 4 19 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Fork 21 4 0
  review_apart.add story review_apart.Save 21 23 0
  review_apart.add story review_apart.Save 4 9 0
  review_apart.add story review_apart.Take 4 21 0
  review_apart.add story review_apart.Judge 0 0 3
  review_apart.add story review_apart.Where 0 3 0
  review_apart.add story review_apart.Save 0 3 0
  review_apart.add story review_apart.Prepare 0 0 3
  review_apart.add story review_apart.Where 0 3 0
}

-- A plan takes the note away while someone renames it. The note stays.
fn raced story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Save 0 2 0
  review_apart.add story review_apart.Fork 20 0 0
  review_apart.add story review_apart.Remove 20 2 0
  review_apart.add story review_apart.Save 0 16 0
  review_apart.add story review_apart.Start 0 20 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Choose 2 1 0
  review_apart.add story review_apart.Racing 0 0 0
  review_apart.add story review_apart.Holds 4 17 0
}

-- Three people save in the candidate apart. Together with Main that is more
-- saves than one branch can name, until somebody saves the candidate. Once
-- its branch is closed the review stops, and another one can start.
fn crowded story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Fork 24 0 0
  review_apart.add story review_apart.Save 24 2 0
  review_apart.add story review_apart.Start 0 24 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Fork 22 4 0
  review_apart.add story review_apart.Save 22 17 0
  review_apart.add story review_apart.Fork 23 4 0
  review_apart.add story review_apart.Save 23 2 0
  review_apart.add story review_apart.Save 4 5 0
  review_apart.add story review_apart.Take 4 22 0
  review_apart.add story review_apart.Take 4 23 0
  review_apart.add story review_apart.Save 0 5 0
  review_apart.add story review_apart.Prepare 0 0 4
  review_apart.add story review_apart.Save 4 5 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Close 0 0 0
  review_apart.add story review_apart.Judge 0 0 1
  review_apart.add story review_apart.Prepare 0 0 1
  review_apart.add story review_apart.Start 0 24 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
}

-- Main binds a definition that is not here, so nothing can be planned from
-- it, in the first join or a later one. Once Main is good again the review
-- goes on. The plan that could not be made is not in its way.
fn absent story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Fork 25 0 0
  review_apart.add story review_apart.Save 25 2 0
  review_apart.add story review_apart.Save 0 25 0
  review_apart.add story review_apart.Start 0 25 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 3 2
  review_apart.add story review_apart.Save 0 26 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Save 0 25 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 3 2
  review_apart.add story review_apart.Judge 0 0 11
  review_apart.add story review_apart.Save 0 26 0
  review_apart.add story review_apart.Judge 0 0 11
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Publish 0 0 0
}

-- Main has a definition back while the candidate's file does not parse, so
-- that join cannot say which definition it took. It asks about the file. With
-- Main's text the join before it asks, which had the definition removed.
fn repaired story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Fork 26 0 0
  review_apart.add story review_apart.Save 26 16 0
  review_apart.add story review_apart.Start 0 26 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Save 0 22 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Save 4 20 0
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 4 0
  review_apart.add story review_apart.Save 4 22 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Publish 0 0 2
  review_apart.add story review_apart.Save 4 9 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Save 4 22 0
  review_apart.add story review_apart.Answer 0 0 0
  review_apart.add story review_apart.Publish 0 0 0
}

-- Main cannot be planned while the candidate does not parse, which waits for
-- Main all the same. An emptied candidate goes by file and takes that Main
-- in. It is then what the next join starts from, which goes by file too. The
-- review ends there, since Main needs its other files in the next one.
fn spoiled story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Fork 28 0 0
  review_apart.add story review_apart.Save 28 16 0
  review_apart.add story review_apart.Start 0 28 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Save 4 20 0
  review_apart.add story review_apart.Save 0 25 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 3 2
  review_apart.add story review_apart.Save 4 22 0
  review_apart.add story review_apart.Save 0 26 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Clear 4 0 0
  review_apart.add story review_apart.Save 0 25 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 5 0
  review_apart.add story review_apart.Save 4 22 0
  review_apart.add story review_apart.Save 4 16 0
  review_apart.add story review_apart.Save 0 26 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 4 0
  review_apart.add story review_apart.Judge 0 2 0
  review_apart.add story review_apart.Publish 0 0 2
}

-- Somebody removes every file from the candidate, and then from Main.
fn emptied story ref buffer review_apart.Line = {
  review_apart.add story review_apart.Save 0 9 0
  review_apart.add story review_apart.Save 0 2 0
  review_apart.add story review_apart.Fork 27 0 0
  review_apart.add story review_apart.Save 27 22 0
  review_apart.add story review_apart.Save 27 16 0
  review_apart.add story review_apart.Start 0 27 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 0 0
  review_apart.add story review_apart.Judge 0 0 0
  review_apart.add story review_apart.Clear 4 0 0
  review_apart.add story review_apart.Judge 0 3 0
  review_apart.add story review_apart.Publish 0 0 2
  review_apart.add story review_apart.Save 4 22 0
  review_apart.add story review_apart.Save 4 16 0
  review_apart.add story review_apart.Judge 0 1 0
  review_apart.add story review_apart.Clear 0 0 0
  review_apart.add story review_apart.Prepare 0 0 0
  review_apart.add story review_apart.Settle 0 5 0
  review_apart.add story review_apart.Judge 0 3 0
  review_apart.add story review_apart.Publish 0 0 2
  review_apart.add story review_apart.Answer 0 0 0
  review_apart.add story review_apart.Publish 0 0 0
}

fn main boots rchan sys.gateway.Boot = {
  var story = buffer review_apart.Line
  review_apart.add (ref story) review_apart.Seed 0 0 0
  review_apart.add (ref story) review_apart.Take 0 1 0
  undone (ref story)
  stale (ref story)
  rivals (ref story)
  twice (ref story)
  raced (ref story)
  crowded (ref story)
  absent (ref story)
  repaired (ref story)
  spoiled (ref story)
  emptied (ref story)
  review_apart.stage boots story
}
