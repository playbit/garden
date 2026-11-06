/* sv/main.c: the M0 supervisor. idea.md section 4, "sv".
 *
 *   sv <image.bin>
 *
 * Loads one cell image at ABI_CELL_RAM_IPA, writes the boot info and the
 * ring header, boots one vCPU at the image and serves the ring on every
 * doorbell until the cell exits or dies.
 *
 * Everything read from the cell's RAM is untrusted: every IPA is bounds
 * checked, every op validated, every unknown value rejected.
 *
 * Exit status: the cell's EXIT code (0..255); 1 when the cell faulted, broke
 * the protocol or could not be run; 2 when sv itself could not start.
 */
#include "abi/abi.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sys.h"
#include "sv/vm.h"

#define EXIT_CELL_DEAD 1
#define EXIT_SV_ERROR 2

static struct vm vm;
static uint8_t *ram;                   /* host view of the cell's RAM */
static volatile struct abi_ring *ring; /* inside ram, at ABI_RING_IPA */
static uint32_t ring_tail;             /* sv's own tail; the cell may not write it */
static uint64_t exit_count;            /* vCPU exits of every kind */
static uint64_t start_ns;

static _Noreturn void die(const char *msg) {
  print_str(SV_STDERR, "sv: ");
  print_str(SV_STDERR, msg);
  print_str(SV_STDERR, "\n");
  sys_exit_group(EXIT_SV_ERROR);
}

/* The cell did something it may not do. Registers, then out. */
static _Noreturn void cell_dead(const char *why) {
  print_str(SV_STDERR, "sv: cell terminated: ");
  print_str(SV_STDERR, why);
  print_str(SV_STDERR, "\n");
  vm_dump_regs(&vm);
  sys_exit_group(EXIT_CELL_DEAD);
}

static uint64_t now_ns(void) {
  struct sys_timespec ts;
  int64_t r = sys_clock_gettime(SYS_CLOCK_MONOTONIC, &ts);
  if (r < 0) {
    die("clock_gettime failed");
  }
  return (uint64_t)ts.sec * 1000000000u + (uint64_t)ts.nsec;
}

/* Is [ipa, ipa + len) inside the cell's RAM? Overflow-safe. */
static int in_ram(uint64_t ipa, uint64_t len) {
  if (ipa < ABI_CELL_RAM_IPA) {
    return 0;
  }
  uint64_t off = ipa - ABI_CELL_RAM_IPA;
  if (off > ABI_CELL_RAM_SIZE) {
    return 0;
  }
  return len <= ABI_CELL_RAM_SIZE - off;
}

static uint8_t *ram_at(uint64_t ipa) {
  return ram + (ipa - ABI_CELL_RAM_IPA);
}

static void load_image(const char *path) {
  int64_t fd = sys_openat(SYS_AT_FDCWD, path, SYS_O_RDONLY | SYS_O_CLOEXEC);
  if (fd < 0) {
    die("cannot open the image");
  }
  /* The image must stay below the boot info page; .bss and the stack live
   * above the image and are the linker script's problem (cell/cell.ld). */
  const uint64_t max = ABI_BOOT_INFO_IPA - ABI_CELL_RAM_IPA;
  uint64_t n = 0;
  /* Bound: every iteration adds at least one byte to n <= max or stops. */
  while (n < max) {
    int64_t r = sys_read(fd, ram + n, max - n);
    if (r == -SYS_EINTR) {
      continue;
    }
    if (r < 0) {
      die("cannot read the image");
    }
    if (r == 0) {
      break;
    }
    n += (uint64_t)r;
  }
  if (n == max) {
    uint8_t probe;
    if (sys_read(fd, &probe, 1) != 0) {
      die("the image does not fit below the boot info page");
    }
  }
  if (n == 0) {
    die("the image is empty");
  }
  print_str(SV_STDERR, "sv: loaded ");
  print_u64(SV_STDERR, n);
  print_str(SV_STDERR, " bytes at ");
  print_hex(SV_STDERR, ABI_CELL_RAM_IPA);
  print_str(SV_STDERR, "\n");
}

/* What the cell's cell_init checks (cell/hcall.c). */
static void write_boot_state(void) {
  struct abi_boot_info *boot = (struct abi_boot_info *)ram_at(ABI_BOOT_INFO_IPA);
  boot->magic = ABI_BOOT_MAGIC;
  boot->ram_ipa = ABI_CELL_RAM_IPA;
  boot->ram_size = ABI_CELL_RAM_SIZE;
  boot->ring_ipa = ABI_RING_IPA;
  boot->ring_size = ABI_RING_SIZE;
  boot->doorbell_ipa = ABI_DOORBELL_IPA;
  boot->reserved[0] = 0;
  boot->reserved[1] = 0;
  ring = (volatile struct abi_ring *)ram_at(ABI_RING_IPA);
  ring->magic = ABI_RING_MAGIC;
  ring->slot_count = ABI_RING_SLOT_COUNT;
  ring->head = 0;
  ring->tail = 0;
  ring_tail = 0;
}

static const char *esr_class_name(uint64_t esr) {
  switch ((esr >> 26) & 0x3f) { /* ESR_EL1.EC */
  case 0x00: return "unknown reason";
  case 0x0e: return "illegal execution state";
  case 0x18: return "trapped system register access";
  case 0x21: return "instruction abort, current EL";
  case 0x22: return "PC alignment fault";
  case 0x25: return "data abort, current EL";
  case 0x26: return "SP alignment fault";
  case 0x2f: return "SError";
  case 0x3c: return "BRK instruction";
  default: return "other";
  }
}

static void print_fault(const struct abi_fault *f) {
  print_str(SV_STDERR, "sv: cell fault: ");
  print_str(SV_STDERR, esr_class_name(f->esr));
  print_str(SV_STDERR, "\n  esr=");
  print_hex(SV_STDERR, f->esr);
  print_str(SV_STDERR, " elr=");
  print_hex(SV_STDERR, f->elr);
  print_str(SV_STDERR, " far=");
  print_hex(SV_STDERR, f->far);
  print_str(SV_STDERR, " spsr=");
  print_hex(SV_STDERR, f->spsr);
  print_str(SV_STDERR, "\n");
  for (uint64_t i = 0; i < 31; i++) {
    print_str(SV_STDERR, i % 4 == 0 ? "  x" : " x");
    print_u64(SV_STDERR, i);
    print_str(SV_STDERR, "=");
    print_hex(SV_STDERR, f->x[i]);
    if (i % 4 == 3 || i == 30) {
      print_str(SV_STDERR, "\n");
    }
  }
  print_str(SV_STDERR, "  sp=");
  print_hex(SV_STDERR, f->sp);
  print_str(SV_STDERR, "\n");
}

static _Noreturn void op_exit(const struct abi_slot *s) {
  int64_t code = (int64_t)s->a;
  uint64_t wall_ns = now_ns() - start_ns;
  print_str(SV_STDERR, "sv: cell exit ");
  print_i64(SV_STDERR, code);
  print_str(SV_STDERR, ": exits=");
  print_u64(SV_STDERR, exit_count);
  print_str(SV_STDERR, " wall=");
  print_u64(SV_STDERR, wall_ns / 1000000u);
  print_str(SV_STDERR, " ms\n");
  if (code < 0 || code > 255) {
    print_str(SV_STDERR, "sv: exit code out of range, exiting 255\n");
    sys_exit_group(255);
  }
  sys_exit_group(code);
}

static _Noreturn void op_panic(const struct abi_slot *s) {
  if (!in_ram(s->a, ABI_FAULT_SIZE)) {
    cell_dead("PANIC record out of bounds");
  }
  struct abi_fault f;
  memcpy(&f, ram_at(s->a), sizeof f); /* a copy: the cell's memory is untrusted */
  print_fault(&f);
  sys_exit_group(EXIT_CELL_DEAD);
}

/* Every op defines a subset of a..f; the rest must be zero (abi/abi.h). */
static int64_t dispatch(const struct abi_slot *s) {
  if (s->flags != 0) {
    return ABI_E_INVALID;
  }
  switch (s->op) {
  case ABI_OP_NOP:
    if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
      return ABI_E_INVALID;
    }
    return 0;
  case ABI_OP_WRITE:
    if ((s->c | s->d | s->e | s->f) != 0) {
      return ABI_E_INVALID;
    }
    if (!in_ram(s->a, s->b)) {
      return ABI_E_BOUNDS;
    }
    if (write_all(SV_STDOUT, ram_at(s->a), s->b) < 0) {
      return ABI_E_IO;
    }
    return (int64_t)s->b;
  case ABI_OP_EXIT:
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
      return ABI_E_INVALID;
    }
    op_exit(s);
  case ABI_OP_CLOCK:
    if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
      return ABI_E_INVALID;
    }
    return (int64_t)now_ns();
  case ABI_OP_PANIC:
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
      cell_dead("PANIC with nonzero unused arguments");
    }
    op_panic(s);
  default:
    return ABI_E_UNSUPPORTED;
  }
}

/* The doorbell: serve every pending slot, then publish tail. The vCPU is
 * stopped while this runs, so the ring cannot change under us; each slot is
 * still copied out before validation. */
static void drain(void) {
  uint32_t head = ring->head;
  if (head >= ABI_RING_SLOT_COUNT) {
    cell_dead("ring head out of range");
  }
  if (ring->tail != ring_tail) {
    cell_dead("cell wrote ring tail");
  }
  uint32_t n = head >= ring_tail ? head - ring_tail : head + ABI_RING_SLOT_COUNT - ring_tail;
  if (n == 0) {
    cell_dead("doorbell with nothing pending");
  }
  uint32_t pos = ring_tail;
  for (uint32_t i = 0; i < n; i++) {
    volatile struct abi_slot *slot = &ring->slots[pos];
    struct abi_slot s;
    s.op = slot->op;
    s.flags = slot->flags;
    s.a = slot->a;
    s.b = slot->b;
    s.c = slot->c;
    s.d = slot->d;
    s.e = slot->e;
    s.f = slot->f;
    s.result = 0;
    slot->result = dispatch(&s);
    pos = (pos + 1 == ABI_RING_SLOT_COUNT) ? 0 : pos + 1;
  }
  ring_tail = head;
  ring->tail = head;
  __asm__ volatile("dmb ish" ::: "memory"); /* results and tail before the vCPU resumes */
}

_Noreturn void sv_main(uint64_t *initial_sp);

_Noreturn void sv_main(uint64_t *initial_sp) {
  uint64_t argc = initial_sp[0];
  const char **argv = (const char **)(initial_sp + 1);
  if (argc != 2) {
    die("usage: sv <image.bin>");
  }
  if (vm_create(&vm) < 0) {
    sys_exit_group(EXIT_SV_ERROR);
  }
  if (vm_map_ram(&vm, ABI_CELL_RAM_IPA, ABI_CELL_RAM_SIZE, &ram) < 0) {
    sys_exit_group(EXIT_SV_ERROR);
  }
  load_image(argv[1]);
  write_boot_state();
  if (vm_vcpu_create(&vm) < 0) {
    sys_exit_group(EXIT_SV_ERROR);
  }
  if (vm_set_entry(&vm, ABI_CELL_ENTRY_IPA, ABI_BOOT_INFO_IPA) < 0) {
    sys_exit_group(EXIT_SV_ERROR);
  }
  start_ns = now_ns();
  /* The one unbounded loop: it ends when the cell exits or dies. */
  for (;;) {
    struct vm_exit e;
    vm_run(&vm, &e);
    exit_count++;
    switch (e.kind) {
    case VM_EXIT_MMIO:
      if (e.addr >= ABI_DOORBELL_IPA && e.addr < ABI_DOORBELL_IPA + ABI_DOORBELL_SIZE) {
        if (e.is_write) {
          drain();
        }
        break; /* a load from the doorbell page reads as zero */
      }
      print_str(SV_STDERR, "sv: MMIO ");
      print_str(SV_STDERR, e.is_write ? "store" : "load");
      print_str(SV_STDERR, " at ");
      print_hex(SV_STDERR, e.addr);
      print_str(SV_STDERR, " len ");
      print_u64(SV_STDERR, e.len);
      print_str(SV_STDERR, "\n");
      cell_dead("access outside RAM and the doorbell");
    case VM_EXIT_INTR:
      break;
    case VM_EXIT_SYSTEM_EVENT:
      cell_dead("system event");
    case VM_EXIT_FAILED:
      cell_dead("the vCPU could not be run");
    }
  }
}
