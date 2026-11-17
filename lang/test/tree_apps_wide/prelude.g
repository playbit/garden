-- An App of a buffer near 2^32 byte: its layout is more than UINT32_MAX bytes,
-- which lang/layout.c covers no rec past, and an app of it is refused,
-- where 32 bits wrapped to a record of a few bytes.

type App = rec name buffer 4294967288 byte, main prog arr byte;
