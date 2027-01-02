/* A frame arrives while select checks the next device. No other event
 * follows. Waiting for one would leave the frame on the reader forever. */
#include "cell/cell.h"

int64_t app_display_frames(int64_t start);
int64_t app_input_events(int64_t start);
struct offer;
void    app_select_start(int64_t count, int64_t fallback, struct offer* offers);
void    app_select_typed(int64_t h, int64_t slot, const uint8_t* name, uint64_t where);
int64_t app_select_wait(void);
int64_t app_select_result(uint64_t* word);
void    app_root_ready(const struct sys_boot_info* boot, uint64_t direction);

static unsigned probes;
static bool     pending;

const struct sys_event* __wrap_cell_event_next(void) {
    static const struct sys_event frame = { .kind = SYS_EVENT_FRAME, .size = 24 };
    if (++probes != 2)
        return NULL;
    pending = true;
    return &frame;
}

void __wrap_cell_event_done(void) {
    cell_assert(pending);
    pending = false;
}

int64_t __wrap_cell_wait(void) {
    cell_write("select: slept over a frame\n", 27);
    cell_exit(1);
}

void cell_main(const struct sys_boot_info* boot) {
    app_root_ready(boot, 0);
    _Alignas(8) uint8_t offers[2 * 48]; /* as the compiler reserves (input/tasks.g) */
    app_select_start(2, 0, (struct offer*)offers);
    app_select_typed(app_display_frames(1), -1, NULL, 0);
    app_select_typed(app_input_events(1), -1, NULL, 0);
    cell_assert(app_select_wait() == 1 && app_select_result(NULL) && !pending);
    cell_write("select: frame delivered\n", 24);
}
