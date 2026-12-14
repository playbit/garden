/* The host's optional clipboard device, port 7 of the console. */
#ifndef BEDROCK_CLIPBOARD_H
#define BEDROCK_CLIPBOARD_H
#include <stdint.h>
struct cell;
struct sys_slot;
int     clipboard_probe(void);
int64_t clipboard_open(struct cell* c, const struct sys_slot* s);
int     clipboard_peer(uint32_t object);
int64_t clipboard_send(
    struct cell* c, const struct sys_slot* slot, uint32_t peer, const uint8_t* bytes);
void clipboard_withdraw(void);
void clipboard_closed(uint32_t endpoint);
void clipboard_grant_left(struct cell* c, uint64_t handle);
void clipboard_resume(void);
int  clipboard_pending(void);
int  clipboard_ready(uint64_t key, uint32_t events);
#endif
