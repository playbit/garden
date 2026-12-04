-- QUIC v1 transport error codes (RFC 9000 section 20) and the TLS
-- alert range (RFC 9001 section 4.8). Zero means no transport error.
const INTERNAL int = 1

const FLOW_CONTROL int = 3
const STREAM_LIMIT int = 4
const STREAM_STATE int = 5
const FINAL_SIZE int = 6
const FRAME_ENCODING int = 7
const TRANSPORT_PARAMETER int = 8
const CONNECTION_ID_LIMIT int = 9
const PROTOCOL_VIOLATION int = 10
const CRYPTO_BUFFER_EXCEEDED int = 13
const KEY_UPDATE int = 14
const AEAD_LIMIT_REACHED int = 15

fn alert description int -> int = 0x100 + description
