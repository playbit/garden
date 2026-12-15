fn main data arr byte = { assert data.len == 8 && try decode int data == 42 }
