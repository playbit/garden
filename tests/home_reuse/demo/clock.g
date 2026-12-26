type Time = rec hours int, minutes int, seconds int

-- A count of seconds in hours, minutes and seconds.
fn split seconds int -> Time = Time { seconds / 3600, seconds / 60 % 60, seconds % 60 }

-- n in two digits, a zero before a single one.
fn two n int -> arr byte = {
  var out = buffer byte
  push out (byte (48 + n / 10 % 10))
  push out (byte (48 + n % 10))
  copy out[0..out.len]
}

-- n in two places, a space before a single digit.
fn blank n int -> arr byte = {
  var out = buffer byte
  push out (if n < 10 then 32 else byte (48 + n / 10 % 10))
  push out (byte (48 + n % 10))
  copy out[0..out.len]
}

-- How long a recording is.
fn length seconds int -> arr byte = copy ""
