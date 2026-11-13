-- An App of a bound near 2^32: its layout is more than UINT32_MAX bytes,
-- which lang/layout.c covers no rec past, and an app of it is refused,
-- where 32 bits wrapped to a record of a few bytes.

type App = rec name bound 4294967288 byte, main prog arr byte;
