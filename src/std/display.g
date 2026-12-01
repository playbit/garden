-- Low-level display operations for the cell that owns the Display.

-- info T d reads the mode and last frame into a record with the display info layout.
fn info d cap Display -> opt T

-- Maps buffer k, 0 or 1. Repeated calls return the same view, rooted in d.
fn map d cap Display, k int -> opt view byte

-- Presents buffer k and gives its frame number. None while the previous frame is outstanding or on refusal.
fn present d cap Display, k int -> opt int

-- frames T gives the stream of presented frames as records of type T.
fn frames -> rchan T
