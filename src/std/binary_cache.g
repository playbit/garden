-- Look up a program by its SHA-256 in this cell's committed binary cache.
-- Returns the exact size and frozen READ | DUPLICATE Memory, or a negative
-- error and None. Never builds, repairs or formats the store.
fn read digest arr 32 byte -> int, opt cap Memory

-- Check the image's asset manifest and the supplied public catalog.
-- Return the number of slots, zero if no assets are needed, or an error.
fn assets binary ref cap Memory, size int, catalog ref opt cap Memory, length int -> int
