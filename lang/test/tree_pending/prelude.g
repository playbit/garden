-- The root: a full name whose first word names no namespace yet, which
-- the root can still make (lang.md 5, E007).

fn top -> int = @newtop.x

fn toptype x @newtop.Item -> int = 1

fn rootdef -> int = 1

fn fulldef x @rootdef.T -> int = 1

fn fullns -> int = @probe

fn capk c cap @Memory -> int = 1
