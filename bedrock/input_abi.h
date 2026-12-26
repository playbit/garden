/* bedrock/input_abi.h: what Bedrock needs of the kernel's event interface,
 * evdev, mirrored from <linux/input.h> and <linux/input-event-codes.h> as
 * bedrock/linux.h mirrors KVM (docs/m5.md 2). A device is /dev/input/eventN;
 * reading it gives struct input_event records, and ioctls say what
 * it is. Nothing else in Bedrock names evdev. */
#ifndef BEDROCK_INPUT_ABI_H
#define BEDROCK_INPUT_ABI_H

#include <stdint.h>

/* <asm-generic/ioctl.h>: an ioctl's number is nr in bits 0..7, the
 * type in 8..15, the size in 16..29, the direction in 30..31. evdev's type
 * is 'E', 0x45, read direction 2, write direction 1. */
#define EVIOC_READ(nr, size) \
    (((uint64_t)2 << 30) | ((uint64_t)(size) << 16) | ((uint64_t)0x45 << 8) | (uint64_t)(nr))

#define EVIOCSCLOCKID 0x400445a0 /* <linux/input.h> _IOW('E', 0xa0, int) */

/* <linux/input.h> struct input_id and the platform bus. */
struct input_id {
    uint16_t bustype, vendor, product, version;
};
#define EVIOCGID  EVIOC_READ(0x02, sizeof(struct input_id))
#define BUS_I2C   0x18
#define BUS_HOST  0x19
#define KEY_POWER 116 /* <linux/input-event-codes.h> */

/* The device's name, up to len bytes with its NUL. */
#define EVIOCGNAME(len) EVIOC_READ(0x06, len)
/* Device properties, one bit per INPUT_PROP_*. */
#define EVIOCGPROP(len)   EVIOC_READ(0x09, len)
#define INPUT_PROP_DIRECT 0x01
/* Which event types the device has: a bit per EV_* in len bytes; ev 0. */
#define EVIOCGBIT(ev, len) EVIOC_READ(0x20 + (ev), len)
/* The first word names the axis, followed by one signed value per slot. */
#define EVIOCGMTSLOTS(len) EVIOC_READ(0x0a, len)
/* An absolute axis's range and value: struct input_absinfo. */
#define EVIOCGABS(abs) EVIOC_READ(0x40 + (abs), sizeof(struct input_absinfo))

struct input_absinfo { /* 24 bytes */
    int32_t value;
    int32_t minimum;
    int32_t maximum;
    int32_t fuzz;
    int32_t flat;
    int32_t resolution;
};

/* One event as read from the device: the time it happened as the kernel's
 * struct timeval, two longs on arm64, then what. A report ends with an
 * EV_SYN of code SYN_REPORT: the values before it are one moment. */
struct input_event { /* 24 bytes */
    int64_t  sec;
    int64_t  usec;
    uint16_t type;
    uint16_t code;
    int32_t  value;
};

#define EV_SYN 0x00
#define EV_KEY 0x01
#define EV_REL 0x02
#define EV_ABS 0x03
#define EV_MAX 0x1f

#define SYN_REPORT  0
#define SYN_DROPPED 3

#define BTN_LEFT   0x110
#define BTN_RIGHT  0x111
#define BTN_MIDDLE 0x112
#define BTN_TOUCH  0x14a
#define KEY_MAX    0x2ff

#define REL_HWHEEL 0x06
#define REL_WHEEL  0x08

#define ABS_X              0x00
#define ABS_Y              0x01
#define ABS_MT_SLOT        0x2f
#define ABS_MT_POSITION_X  0x35
#define ABS_MT_POSITION_Y  0x36
#define ABS_MT_TRACKING_ID 0x39

_Static_assert(sizeof(struct input_absinfo) == 24, "input_absinfo is 24 bytes");
_Static_assert(sizeof(struct input_event) == 24, "input_event is 24 bytes on arm64");
_Static_assert(EVIOCGABS(ABS_X) == 0x80184540, "EVIOCGABS(ABS_X)");
_Static_assert(EVIOCGBIT(0, 4) == 0x80044520, "EVIOCGBIT(0, 4)");
_Static_assert(EVIOCGPROP(4) == 0x80044509, "EVIOCGPROP(4)");

#endif /* BEDROCK_INPUT_ABI_H */
