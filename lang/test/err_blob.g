-- expect: E010 SHORT:1 Literal a blob id is the base58 of 32 bytes
-- expect: E010 DIGIT:1 Literal a blob id is the base58 of 32 bytes
-- expect: E010 LONG:1 Literal a blob id is the base58 of 32 bytes
-- A blob id that is not the base58 of 32 bytes (lang.md 3, "Blobs"): for
-- its length, for a character outside the alphabet, or for a value past
-- 32 bytes.
const SHORT str = blob "abc"
const DIGIT str = blob "0Ggw4WRqbECb2hXL66k8wkk7bUb4DbRgQko9mEDAQRKF"
const LONG str = blob "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
