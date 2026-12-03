-- A counted duplex byte Channel for interoperation with a C peer. Only
-- offer makes this local handle. Zero means success, negative values are
-- supervisor errors. The remote end gets SEND and RECV.
fn offer control ref wchan arr byte, header str -> int, opt cap Mailbox

-- Poll one message without parking or leaving a receive credit. The result
-- is its byte count, -7 when none is ready, or another negative error.
-- At most one Memory gift is accepted. A refused message retires its gifts.
fn read port ref cap Mailbox, bytes view byte -> int, opt cap Memory

-- Post one message, moving its optional Memory with READ alone. The gift
-- is consumed on success or failure. No message is queued on refusal.
fn write port ref cap Mailbox, bytes str, gift opt cap Memory -> bool
