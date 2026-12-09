const FIRST str = blob "11111111111111111111111111111111"

const SECOND str = blob "BGgw4WRqbECb2hXL66k8wkk7bUb4DbRgQko9mEDAQRKF"

const AGAIN str = blob "BGgw4WRqbECb2hXL66k8wkk7bUb4DbRgQko9mEDAQRKF"

fn parameter n int = { assert SECOND.len == n }

fn result -> int = SECOND.len

fn main = parameter 7

fn shared = { assert SECOND.len == AGAIN.len }

fn both = { assert FIRST.len + SECOND.len > 0 }
