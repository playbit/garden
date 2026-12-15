-- Consume a duplex C peer, using one typed protocol in both directions.
fn split port cap Mailbox -> wchan T, rchan T

-- A counted duplex byte Channel for interoperation with a C peer.
-- The remote end gets SEND and RECV. Zero means success. A negative
-- result is the Bedrock error.
fn offer control ref wchan arr byte, header str -> int, opt cap Mailbox

-- Poll one message without parking or leaving a receive credit. The result
-- is its byte count, -7 when none is ready, or another negative error.
-- At most one Memory gift is accepted. A refused message retires its gifts.
fn read port ref cap Mailbox, bytes view byte -> int, opt cap Memory

-- Post one message, moving its optional Memory with READ alone. The gift
-- is consumed on success or failure. No message is queued on refusal.
fn write port ref cap Mailbox, bytes str, gift opt cap Memory -> bool

-- A temporary SEND and RECV handle for a duplex port with DUPLICATE.
-- Use one reader at a time. The new handle has no delegation rights.
fn duplicate port ref cap Mailbox -> opt cap Mailbox

-- Consume a received endpoint for local byte-stream I/O. Both directions
-- share its capability. For a receive-only grant, discard the writer.
fn open port cap Mailbox -> wchan arr byte, rchan arr byte

-- The bytes of one cross-cell message and its optional Memory attachment.
type Packet = rec size int, gift opt cap Memory, bytes arr 4000 byte

-- Consume a duplex endpoint. Its outgoing direction sends byte messages.
-- Its incoming direction takes one message per receive, checking and
-- retiring invalid attachments as a typed channel does.
fn packets port cap Mailbox -> wchan arr byte, rchan mailbox.Packet

-- Configure a counted receiver before it processes its first message.
-- The first u32 selects full size for fullKind or exactly prefix bytes otherwise.
-- The shorter form ends in zeros and both undergo ordinary wire checks.
fn padded input ref rchan T, prefix int, fullKind u32 -> bool

-- Watch a typed input. A malformed message wakes a waiting receiver with
-- None. Test valid to acknowledge the fault and resume receiving.
fn valid input ref rchan T -> bool

-- Submit a typed message without waiting for its receiver. True means
-- delivered, buffered, or pending across cells. The message moves either way.
fn post output wchan T, message T -> bool

-- Post bytes on a cross-cell writer. Returns the send sequence (0 if
-- buffered or delivered) or the Bedrock error.
fn submit writer ref wchan arr byte, bytes str -> int

-- Submit bytes with a READ-only clone. The writer retains its Memory.
-- Returns the send sequence (0 for delivery) or the Bedrock error.
fn share writer ref wchan arr byte, bytes str, memory ref cap Memory -> int

-- Post 1–16 equal-size messages from consecutive bytes in one doorbell.
-- Each result is the send sequence or error for its message.
fn submit_many writer ref wchan arr byte, bytes str, width int, results view int -> bool

-- Prefetch up to 16 messages on a drained cross-cell byte channel. A sole
-- nondelegable device reader can request future arrivals in this batch.
-- A newly imported reader can retry after yielding while its traffic settles.
-- False if the reader cannot issue the batch; recv still works.
fn prefetch input ref rchan arr byte, count int -> bool
