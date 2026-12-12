-- Input events for the cell holding the Input capability.

-- events T gives the input stream as records with the sys_input layout.
fn events -> rchan T

-- Report the focused field's caret in normalized display coordinates.
fn caret input cap Input, generation u32, field u32, x f32, y f32, w f32, h f32 -> bool

-- Write whole sys_input records to the Input with WRITE. The result is
-- the accepted count, or the supervisor's error.
fn write input ref cap Input, records str -> int
