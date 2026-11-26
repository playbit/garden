#pragma once
#include "cell/cell.h"

struct cell_obj_id {
    uint64_t words[2];
};

/* A root token identifies a persistent definition inside this binary. */
struct cell_obj_type {
    uint8_t        hash[32];
    uint32_t       size;  /* fixed size, or zero for a variable-size payload */
    uint32_t       guard; /* guard slots after a growing run; zero for a fixed payload */
    uint32_t       schema_len;
    const uint8_t* schema;
    int (*check)(const uint8_t*, int64_t);
};
void cell_obj_new(
    uint32_t                    root,
    struct cell_obj_id*         field,
    const struct cell_obj_type* type,
    const void*                 value,
    uint64_t                    bytes);
int64_t cell_obj_open(uint32_t root, struct cell_obj_id* field, const struct cell_obj_type* type);
void  cell_obj_move(uint32_t from, struct cell_obj_id* src, uint32_t to, struct cell_obj_id* dest);
void* cell_obj_ref(int64_t handle);
void  cell_obj_drop(int64_t handle);
void  cell_obj_prepare(
    const uint32_t* roots,
    uint32_t        count,
    int64_t*        put,
    uint32_t*       nput,
    int64_t*        retire,
    uint32_t*       nretire);
void cell_obj_committed(void);
