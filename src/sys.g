-- Garden system programs and the records of the supervisor interface.

-- The boot and input records that G programs receive from the system (cell/sys.h).
type BootKind = enum#u32 BootDisplay#1 | BootClient#2 | BootGone#3 | BootInput#4 | BootExited#5 | BootAgent#6 | BootSystem#7 | BootTree#8 | BootPeer#9 | BootOwner#10 | BootWords#11 | BootBinary#12 | BootInit#13 | BootGpuRing#14 | BootGpu#15 | BootSource#16 | BootGpuCell#17

type InputKind = enum#u32 Move#1 | Button#2 | Wheel#3 | Key#4

-- An input record, struct sys_input.
type InputRecord = rec
  kind InputKind,
  code u32,
  value i32,
  x i32,
  y i32,
  gesture u32,
  time u64,
  logical u32,
  textsize u32,
  text arr 32 byte
