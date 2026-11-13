-- The compositor's protocol: its messages are bytes under a name.

-- A message of the protocol: the bytes of a rec, its kind the leading
-- word.
type Msg = arr byte;
