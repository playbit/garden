-- A counted duplex byte Channel for interoperation with a C peer.
-- The remote end gets SEND and RECV. Zero means success. A negative
-- result is the supervisor error.
fn offer control ref wchan arr byte, header str -> int, opt cap Mailbox

-- Poll one message without parking or leaving a receive credit. The result
-- is its byte count, -7 when none is ready, or another negative error.
-- At most one Memory gift is accepted. A refused message retires its gifts.
fn read port ref cap Mailbox, bytes view byte -> int, opt cap Memory

-- Post one message, moving its optional Memory with READ alone. The gift
-- is consumed on success or failure. No message is queued on refusal.
fn write port ref cap Mailbox, bytes str, gift opt cap Memory -> bool

-- Consume a received duplex endpoint for local byte-stream I/O. Both
-- directions share its one capability until the last direction is dropped.
fn open port cap Mailbox -> wchan arr byte, rchan arr byte

-- Watch a typed input. A malformed message wakes a waiting receiver with
-- None. Test valid to acknowledge the fault and resume receiving.
fn valid input ref rchan T -> bool

-- Submit a typed message without waiting for its receiver. True means
-- delivered, buffered, or pending across cells. The message moves either way.
fn post output wchan T, message T -> bool
