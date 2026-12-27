-- Garden system programs and the records of the Bedrock interface.

-- The boot and input records that G programs receive from the system (cell/sys.h).
type BootKind = enum#u32 BootDisplay#1 | BootClient#2 | BootGone#3 | BootInput#4 | BootExited#5 | BootAgent#6 | BootSystem#7 | BootTree#8 | BootPeer#9 | BootOwner#10 | BootWords#11 | BootBinary#12 | BootInit#13 | BootGpuRing#14 | BootGpu#15 | BootSource#16 | BootGpuCell#17

type InputKind = enum#u32 Move#1 | Button#2 | Wheel#3 | Key#4 | Composition#5 | Touch#6

-- Move, Button and Wheel use the logical word for the pointer source.
const POINTER_TOUCH u32 = 1

-- InputRecord.gesture of a Button that INPUT_WRITE made, as an agent's is.
-- Bedrock says it. Zero means a device or a boot script.
const BUTTON_WRITTEN u32 = 1

-- A complete evdev report in InputRecord's 192-byte payload. Device
-- zero belongs to INPUT_WRITE. The other eight are physical devices.
type TouchSample = rec id u32, x i32, y i32

type TouchSamples = rec points arr 16 TouchSample

-- Three-finger horizontal motion addressed to the desktop.
const WHEEL_PAN u32 = 2

-- Four-finger vertical motion addressed to the desktop.
const WHEEL_SKY u32 = 3

-- Wheel phases in InputRecord.gesture. A plain wheel has phase zero.
const WHEEL_BEGIN u32 = 1

const WHEEL_CHANGE u32 = 2
const WHEEL_END u32 = 3
const WHEEL_CANCEL u32 = 4
const WHEEL_MOMENTUM u32 = 5

-- An input record, struct sys_input. Outside composition, start and
-- end carry the fractional parts of x and y in 1/65536 Display pixels.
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
  text arr 32 byte,
  more arr 160 byte,
  start u32,
  end u32

-- The packet keeps the first 32 key bytes at their original place.
fn inputpayload r InputRecord -> arr 192 byte = {
  var out = arr 192 byte
  for i in 0..32 { out[i] = r.text[i] }
  for i in 0..160 { out[32 + i] = r.more[i] }
  out
}
