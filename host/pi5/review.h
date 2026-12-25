/* Private Pi operator to DSI presenter. A blank page restores the most
 * recent desktop frame. No cell holds either end of this socket. */
#ifndef PI_REVIEW_H
#define PI_REVIEW_H
#define REVIEW_PATH "/review/display"
struct review_page {
    char lines[15][72];
};
int  review_visible(void);
void review_key(void);
#endif
