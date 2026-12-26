/* bedrock/input.h: the thin layer over the host's input devices, the
 * "input_poll" of docs/project.md decision 2 (docs/m5.md 2 and 3). bedrock/input.c
 * finds the keyboard and the pointer among the kernel's event devices
 * and turns what they send into struct sys_input records for the Input's
 * holder; bedrock/input_script.c makes the same records from input=<file>.
 * Nothing else in Bedrock names evdev. Every call is from the main thread. */
#ifndef BEDROCK_INPUT_H
#define BEDROCK_INPUT_H

#include <stdint.h>

#include "cell/sys.h"
#include "bedrock/cell.h"
#include "bedrock/display.h"

#define INPUT_DEVICES_MAX SYS_TOUCH_DEVICES /* event nodes Bedrock looks at; the Mac gives two */
#define INPUT_SCAN_NS     100000000         /* 100 ms between looks for devices */
#define INPUT_SCAN_TRIES  30                /* 3 s: USB enumeration takes a fraction of one */

/* Once on the Pi desktop after display setup, before evdev discovery. */
void input_probe_panel(void);

/* Opens every event device there is and joins the main thread's wait with
 * each; the kernel enumerates USB after init starts, so a timer looks
 * again every INPUT_SCAN_NS for INPUT_SCAN_TRIES or until the table is
 * full. The Mac port needs no further scan. Says what each is and keeps the
 * pointer's axes scaled to the mode. Without devices Bedrock runs on. */
void input_open(const struct display_mode* mode);
/* A descriptor of the main thread's wait is readable: a device's events,
 * turned into records and given to the holder, or the scan's tick, or
 * the script's. 1 when fd was the layer's, else 0. */
int input_readable(int64_t fd, uint32_t signals);
/* At the end of a run: how many records slow holders lost, if any. */
void input_report(void);
/* c is no longer the Input's holder: what it lost counts for the report.
 * Under the lock, from a cell's thread. */
void input_holder_gone(const struct cell* c);
/* Whether input may still come: a device is open, or the script has
 * events left. The deadlock rule asks before it ends a run of waiters. */
int input_pending(void);

/* Under the Bedrock lock, a move sets the pointer, every other
 * record carries it. Script and INPUT_WRITE moves set whole pixels. */
void input_pointer_set(int32_t x, int32_t y);
void input_pointer(int32_t* x, int32_t* y);
/* Deliver to the Input's holder under the same lock (docs/m6.md 4). */
void input_inject(struct sys_input* r);
/* Validate key metadata before accepting a batch. Resolve layout-less keys
 * under the input lock, in delivery order, after the whole batch is valid. */
void input_caret(const struct sys_input_caret* report); /* Bedrock lock held */
int  input_mark_valid(const struct sys_input* r);
int  input_key_valid(const struct sys_input* r);
/* The last logical key at each evdev position, and how many positions still
 * hold each logical modifier. A release retires only its own position. */
struct input_keys {
    uint32_t logical[0x300]; /* KEY_MAX + 1 */
    uint16_t modifiers[4];   /* Shift, Control, Alt, Meta */
};
void input_key_resolve(struct sys_input* r, struct input_keys* held);

/* input=<file> (docs/m5.md 2): the file read from the share and parsed at
 * boot, its records delivered at their times from a timerfd in the main
 * loop. A line that does not parse ends the run with its number. */
void input_script_open(const char* path, const struct display_mode* mode);
/* One such line without its time, delivered now (bedrock/sim.c). */
void input_script_line(const char* line, const struct display_mode* mode);

#endif /* BEDROCK_INPUT_H */
