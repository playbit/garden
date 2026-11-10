-- expect: E006 None:0 Duplicate None is the opt constructor
-- expect: E006 Some:0 Duplicate Some is the opt constructor
-- expect: E006 Wrap:0 Duplicate None is the opt constructor
-- Some and None are the opt constructors and no definition's: the checker
-- knows them by their text, so a constant named None would be two things.
const None int = 7;
type Some = rec a int;
type Wrap = enum Full a int | None;
