-- expect: E027 main:4 Moved wait moved at main:3
-- A spawn's name is no argument (lang.md 4, "Actors"): the arguments
-- after it move into the new cell as an unnamed spawn's do, the last
-- among them, so a use of one after the spawn is refused.
persist count int;
fn counter out wchan int, wait rchan int = { count = count + 1; commit count; try send out count; for v in wait { }; };
fn main = {
  let tx, rx = channel int;
  let hold, wait = channel int;
  let c = try spawn counter "fred" tx wait;
  for v in wait { };
};
