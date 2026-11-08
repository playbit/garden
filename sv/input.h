/* sv/input.h: the thin layer over the host's input devices, the
 * "input_poll" of docs/project.md decision 2 (docs/m5.md 2). sv/input.c finds
 * the keyboard and the pointer among the kernel's event devices and turns
 * what they send into records; nothing else in sv names evdev. Every call
 * is from the main thread. */
#ifndef SV_INPUT_H
#define SV_INPUT_H

#include <stdint.h>

#include "sv/display.h"

#define INPUT_DEVICES_MAX 8         /* event nodes sv looks at; the Mac gives two */
#define INPUT_SCAN_NS     100000000 /* 100 ms between looks for devices */
#define INPUT_SCAN_TRIES  30        /* 3 s: USB enumeration takes a fraction of one */

/* One thing that happened, with the pointer where it was. */
#define INPUT_MOVE   1 /* x, y */
#define INPUT_BUTTON 2 /* code: INPUT_BUTTON_*; value: 1 down, 0 up */
#define INPUT_WHEEL  3 /* code: 0 vertical, 1 horizontal; value: the steps */
#define INPUT_KEY    4 /* code: the kernel's KEY_*; value: 1 down, 0 up, 2 repeat */

#define INPUT_BUTTON_LEFT   1
#define INPUT_BUTTON_MIDDLE 2
#define INPUT_BUTTON_RIGHT  3

struct input_record {
    uint32_t kind; /* INPUT_* */
    uint32_t code;
    int32_t  value;
    int32_t  x, y; /* the pointer, in the display's pixels */
    uint64_t time_ns;
};

/* Opens every event device there is and joins the main thread's wait with
 * each; the kernel enumerates USB after init starts, so a timer looks
 * again every INPUT_SCAN_NS for INPUT_SCAN_TRIES, until a keyboard and a
 * pointer are found. Says on the console what each is; keeps the
 * pointer's axes scaled to the mode. Without devices sv runs on. */
void input_open(const struct display_mode* mode);
/* A descriptor of the main thread's wait is readable: a device's events,
 * turned into records, each given to record_arrived (docs/m5.md 3; in step
 * 1, printed), or the scan's tick. 1 when fd was the layer's, else 0. */
int input_readable(int64_t fd);

#endif /* SV_INPUT_H */
