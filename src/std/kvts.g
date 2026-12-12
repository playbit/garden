-- Compare two immutable key sets with the KVTS engine. A cell has one
-- scratch tree. Reset discards it, including any interrupted session.
-- Keys have clock 1 and an empty value. Negative results are errors.
fn reset hashkey str -> int

fn insert key str -> int

-- Seal the set. Pullers collect missing keys, servers answer one pull.
fn begin pulling bool -> int

-- Supply one complete frame after INPUT. Drain next even on peer refusal.
fn feed frame str -> int

-- One step returns a tag and the number of bytes written to dst. Send
-- OUTPUT to the peer. KEY is a missing key. INPUT needs the next frame.
fn next dst view byte -> int, int

const DONE int = 0
const INPUT int = 1
const OUTPUT int = 2
const KEY int = 3

-- KVTS_FRAME_MAX (lib/kvts.h): header, overhead, longest key and leaf.
const FRAME_MAX int = 8 + 1024 + 510 + 1048576

-- A single session per cell also serves persistent trees. Only the
-- raw replicator can open by ID. Pull writes one transaction and returns
-- the committed root in dst on DONE. A live holder makes the open busy.
fn pull id str -> int

-- Serve a committed snapshot or collect its winning remote leaves.
-- Neither opens a writer. DONE reports the count of winners on a pull.
fn snapshot id str, collect bool -> int

-- A selected private snapshot must match the logical store's tree key.
fn selected grant ref cap Space, logical str, collect bool -> int

-- Abandon an unfinished snapshot when its peer goes away.
fn cancel

-- One 8-aligned sync_entry, key and authenticated entry for the owner.
const LEAF int = 4
