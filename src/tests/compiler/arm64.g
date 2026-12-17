-- A single corpus shared with the independent assembler check.
-- A single available register cannot represent both live values.
fn run target sys.compiler.input.Target = {
  use sys.compiler.arm64 sys.compiler sys.compiler.ssa sys.compiler.reg
  var p = arm64.Page { }
  assert arm64.begin p target
  arm64.word p (arm64.move 30 0)
  arm64.constant p 0 0
  arm64.constant p 30 65535
  arm64.constant p 30 (-1)
  arm64.constant p 3 0x7fffffffffffffff
  arm64.constant p 4 (-0x7fffffffffffffff - 1)
  arm64.constant p 5 (-65537)
  arm64.word p (arm64.triple 0xab000000 0 30 0)
  arm64.word p (arm64.triple 0x38606800 30 0 30)
  arm64.word p (arm64.triple 0x38206800 0 30 0)
  arm64.word p (arm64.cmp 30 0)
  for op in ssa.EQ..ssa.INBOUNDS + 1 { arm64.word p (arm64.cset 30 (arm64.condition op)) }
  arm64.word p (arm64.cset 0 (arm64.condition ssa.OVERFLOW))
  arm64.word p (arm64.branch (-134217728))
  arm64.word p (arm64.branch 134217724)
  arm64.word p (arm64.zero 0 (-1048576))
  arm64.word p (arm64.zero 30 1048572)
  arm64.word p 0x53001c21
  arm64.word p 0xd4200000
  arm64.word p 0xd65f03c0
  arm64.word p (arm64.immediate 0x91000000 30 0 0)
  arm64.word p (arm64.immediate 0xb1000000 0 30 4095)
  arm64.word p (arm64.triple 0x8b000000 30 0 30)
  arm64.word p (arm64.immediate 0x39400000 0 30 4095)
  arm64.word p (arm64.immediate 0x39000000 30 0 0)
  arm64.word p (arm64.immediate 0xf100001f 0 30 4095)
  arm64.word p (arm64.conditional 0 (-1048576))
  arm64.word p (arm64.conditional 13 1048572)
  assert arm64.immediate 0x91000000 3 4 (-1) == 0 && arm64.immediate 0x91000000 3 4 4096 == 0
  assert arm64.conditional 14 0 == 0 && arm64.conditional 0 2 == 0
  var c = arm64.Copies { }
  arm64.assign c 3 4
  arm64.assign c 4 5
  arm64.assign c 5 3
  arm64.assign c 6 4
  arm64.moves p c
  assert p.error == 0 && c.pending == 0
  print "arm64 vectors\n"
  for i in 0..(p.size - target.header) / 4 {
    print "arm64 word " (load u32 p.bytes (target.header + i * 4)) "\n"
  }
  assert arm64.branch 2 == 0 && arm64.branch 134217728 == 0 && arm64.branch (-134217732) == 0
  assert arm64.zero 0 (-2) == 0 && arm64.zero 0 1048576 == 0 && arm64.zero 0 (-1048580) == 0
  assert arm64.zero 31 0 == 0 && arm64.move (-1) 0 == 0 && arm64.move 0 31 == 0
  assert arm64.cset 0 14 == 0 && arm64.triple 0xab000000 0 31 0 == 0
  for _ in 0..(arm64.LIMIT - p.size) / 4 { arm64.word p 0xd65f03c0 }
  assert p.size == arm64.LIMIT && p.error == 0
  arm64.word p 0xd65f03c0
  assert p.error == arm64.TOO_BIG && p.size == 0
  assert arm64.begin p target
  arm64.word p (arm64.move 31 0)
  assert p.error == arm64.BAD_OPERAND && p.size == 0
  var f = ssa.Func { entry = 1, nb = 1, nv = 3 }
  f.blocks[1] = ssa.Block { first = 1, end = 4, term = ssa.RETURN, ctrl = 3 }
  f.values[1] = ssa.Value { op = ssa.CONST, ty = ssa.INT, block = 1 }
  f.values[2] = ssa.Value { op = ssa.CONST, ty = ssa.INT, block = 1, imm = 1 }
  f.values[3] = ssa.Value { op = ssa.ADD, ty = ssa.INT, block = 1, a = 1, b = 2 }
  var registers = arr reg.SLOTS int
  assert !reg.allocate f registers 1
  assert reg.allocate f registers 3
  assert registers[1] != registers[2]
}
