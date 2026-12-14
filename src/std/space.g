-- Read a prefix of one committed block into dst. Returns the Space's
-- block count or a negative error. The grant stays with the caller.
fn read space ref cap Space, block int, dst view byte -> int
