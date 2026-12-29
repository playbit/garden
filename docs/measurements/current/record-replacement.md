# Replacing a whole record with slices, M5 Max, ns

Native G assigns a record with 104 bytes of slices from a call in 64 ns, and
from a construction in 13 ns. On new pages it takes 73 and 23 ns. The C path
takes 23 and 8 ns, and 31 and 17 ns on new pages.

- [Dec 27, replacing whole records with slices](../native-record-replacement.md)
