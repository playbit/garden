-- expect: E005 Alone:0 UnknownType "point" is not a type
-- point with no type after it is no word of a type definition (lang.md 2,
-- "Points"): it is the name it is everywhere else, and no type's.
type Alone = point
