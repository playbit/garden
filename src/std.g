-- Shared G libraries for Garden programs, including UI, WebGPU and QUIC.

-- Copy equal byte ranges, including overlapping slices of one mapping.
-- A length mismatch ends the cell. Publish shared bytes separately.
fn blit dst view byte, src str
