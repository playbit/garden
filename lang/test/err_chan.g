-- expect: E026 f:1 Stacks chan arr byte carries a variable-size value; a channel in a cell carries fixed-size values
-- A channel in a cell carries fixed-size values (lang.md 4): its buffer
-- and the frames that hold a value in flight are laid out at compile
-- time; variable-size messages cross cells through sv (A7).
fn f = { let ch = channel arr byte; };
