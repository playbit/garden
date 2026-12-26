/* Ring decisions after lookup, checked by Lean. */
static const struct sample {
    uint32_t kind, held;
    uint64_t request;
    bool     allowed;
} trace[] = {
#include "clone.inc"
};

#define COUNT (sizeof trace / sizeof trace[0])
