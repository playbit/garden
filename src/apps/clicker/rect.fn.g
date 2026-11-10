-- Rect i of the grid, on or off: a node whose unnamed fields are zero.
fn rect ring view byte, i int = put ring Node { id = FIRST_RECT + u32 i, kind = NODE_RECT, x = i32 (40 + i % 4 * 160), y = i32 (60 + i / 4 * 120), w = 120, h = 80, color = (if on[i] then ON else OFF), flags = NODE_INPUT } "";
