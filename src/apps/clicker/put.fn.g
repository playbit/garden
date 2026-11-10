-- A record of the node and its text into the ring, padded to 16 behind a
-- padding record when it would cross the end (cell/scene.h): the head is
-- the free-running count of bytes written, the tail the compositor's of
-- bytes read, told in its last Frame, and the store of the head is what
-- publishes the record.
fn put ring view byte, n Node, text view byte = {
  let body = 112 + text.len;
  let size = (16 + body + 15) / 16 * 16;
  let cap = RING_SIZE - RING_HEADER;
  let head = int (load u64 ring 8);
  var pos = head % cap;
  var pad = 0;
  if cap - pos < size then pad = cap - pos;
  if cap - (head - tail) < pad + size then panic "clicker: FAILED: NODE_PUT into the ring\n";
  if pad != 0 then {
    seq = seq + 1;
    store ring (RING_HEADER + pos) Record { u32 pad, RECORD_PAD, seq };
    pos = 0;
  };
  seq = seq + 1;
  store ring (RING_HEADER + pos) Record { u32 size, RECORD_NODE_PUT, seq };
  store ring (RING_HEADER + pos + 16) n;
  for k in 0..text.len { ring[RING_HEADER + pos + 128 + k] = text[k]; };
  let lo = RING_HEADER + pos + 16 + body;
  let hi = RING_HEADER + pos + size;
  for k in lo..hi { ring[k] = 0; };
  store ring 8 (u64 (head + pad + size));
};
