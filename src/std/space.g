-- Read a prefix of one committed block into dst. Returns the Space's
-- block count or a negative error. The grant stays with the caller.
fn read space ref cap Space, block int, dst view byte -> int

-- Replace whole consecutive blocks and commit the Space synchronously.
-- Use the sole live grant, unmapped. A negative result leaves the
-- committed revision unchanged. Drop the grant to abandon pending edits.
fn write space ref cap Space, block int, bytes str -> int
