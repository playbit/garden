-- The clipboard service's host device.

-- Opens a session and gives its write and read ends. Both are None on refusal.
fn open device ref cap Clipboard -> opt wchan arr byte, opt rchan arr byte
