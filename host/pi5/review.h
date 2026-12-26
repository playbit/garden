/* Private Pi operator to DSI presenter. A blank page restores the most
 * recent desktop frame. No cell holds either end of this socket. */
#ifndef PI_REVIEW_H
#define PI_REVIEW_H
#define REVIEW_PATH "/review/display"
/* Landscape display pixels. Distinct targets prevent a double tap
 * on Prepare from selecting the resulting build. */
enum {
    REVIEW_TOP = 638,
    REVIEW_BOTTOM = 704,
    REVIEW_CLOSE = 64,
    REVIEW_PREPARE = 456,
    REVIEW_SELECT = 848,
    REVIEW_WIDTH = 368
};
struct review_page {
    unsigned active;
    char     lines[15][72];
};
int  review_visible(void);
void review_key(void);
#endif
