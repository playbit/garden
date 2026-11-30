-- A unit is found as any name is, from here outward, and no local hides
-- it: the local ms is a number, and the ms after a number the root's.
fn span -> Duration = {
  let ms = 2
  ms * 1@ms + 3ms
}

-- cm and mm are a.len's, a sibling's: one word of its namespace says
-- which. KB is a's, found from here.
fn sizes -> int = 2a.len.cm / 1@a.len.mm + 4@a.KB / 1KB
