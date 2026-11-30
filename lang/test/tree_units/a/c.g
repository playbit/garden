type Tick = int

const ms Tick = 1

-- This namespace has an ms of its own, so the root's is written in full.
fn mixed -> int = 5@ms / 1@ms + 7ms / 1a.c.ms
