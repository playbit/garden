-- expect: E005 field:0 UnknownType "point" is not a type
-- point is a word directly after a type definition's "=" and nowhere else
-- (lang.md 2, "Points"): a parameter's type is no point of a span, since a
-- point is a type by its name.
fn field p point Duration = { }
