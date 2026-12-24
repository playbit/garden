/* The system key map for input without a host layout. A host or a script
 * that resolved a key may give it empty text (a dead key or a chord). */
#include "bedrock/input.h"

/* By code, from KEY_1 (2) to KEY_SLASH (53): the plain and the shifted character. */
static const char plain[52] = {
    '1', '2', '3',  '4', '5', '6',  '7', '8', '9', '0', '-', '=', 0,   0,   'q', 'w', 'e', 'r',
    't', 'y', 'u',  'i', 'o', 'p',  '[', ']', 0,   0,   'a', 's', 'd', 'f', 'g', 'h', 'j', 'k',
    'l', ';', '\'', '`', 0,   '\\', 'z', 'x', 'c', 'v', 'b', 'n', 'm', ',', '.', '/',
};
static const char shifted[52] = {
    '!', '@', '#', '$', '%', '^', '&', '*', '(', ')', '_', '+', 0,   0,   'Q', 'W', 'E', 'R',
    'T', 'Y', 'U', 'I', 'O', 'P', '{', '}', 0,   0,   'A', 'S', 'D', 'F', 'G', 'H', 'J', 'K',
    'L', ':', '"', '~', 0,   '|', 'Z', 'X', 'C', 'V', 'B', 'N', 'M', '<', '>', '?',
};

/* Logical actions belong to physical presses, including two positions both
 * remapped to the same left modifier. Only their own releases remove them. */
static int modifier(uint32_t logical) {
    switch (logical) {
        case SYS_KEY_NAMED + 42:
        case SYS_KEY_NAMED + 54:  return 0;
        case SYS_KEY_NAMED + 29:
        case SYS_KEY_NAMED + 97:  return 1;
        case SYS_KEY_NAMED + 56:
        case SYS_KEY_NAMED + 100: return 2;
        case SYS_KEY_NAMED + 125:
        case SYS_KEY_NAMED + 126: return 3;
        default:                  return -1;
    }
}

void input_key_resolve(struct sys_input* r, struct input_keys* held) {
    if (r->kind != SYS_INPUT_KEY || r->code >= sizeof held->logical / sizeof held->logical[0])
        return;
    uint32_t last = held->logical[r->code];
    if (!r->value && !r->logical)
        r->logical = last;
    uint32_t key = r->logical ? r->logical : SYS_KEY_NAMED + r->code;
    int      old = modifier(last), next = r->value ? modifier(key) : -1;
    if (old != next) {
        if (old >= 0)
            held->modifiers[old]--;
        if (next >= 0)
            held->modifiers[next]++;
    }
    if (r->logical != 0) {
        held->logical[r->code] = r->value ? r->logical : 0;
        return;
    }
    uint8_t base = 0, typed = 0;
    if (r->code == 57) {
        base = typed = ' ';
    } else if (r->code >= 2 && r->code <= 53) {
        base = (uint8_t)plain[r->code - 2];
        typed = held->modifiers[0] ? (uint8_t)shifted[r->code - 2] : base;
    }
    r->logical = base == 0 ? SYS_KEY_NAMED + r->code : base >= 'a' && base <= 'z' ? base : typed;
    held->logical[r->code] = r->value ? r->logical : 0;
    if (r->value != 0 && typed != 0 && !held->modifiers[1] && !held->modifiers[2]
        && !held->modifiers[3])
    {
        r->text[0] = typed;
        r->text_size = 1;
    }
}

static int utf8_valid(const uint8_t* text, uint32_t size) {
    for (uint32_t i = 0; i < size;) { /* Bound: SYS_MARK_TEXT_MAX. */
        uint32_t c = text[i++];
        if (c < 128)
            continue;
        if (c < 0xc2 || c > 0xf4)
            return 0;
        uint32_t n = c < 0xe0 ? 1 : c < 0xf0 ? 2 : 3;
        if (n > size - i)
            return 0;
        uint32_t cp = c & (0x7fu >> (n + 1));
        for (uint32_t j = 0; j < n; j++) {
            uint32_t b = text[i++];
            if ((b & 0xc0) != 0x80)
                return 0;
            cp = (cp << 6) | (b & 63);
        }
        if ((n == 2 && cp < 0x800) || (n == 3 && cp < 0x10000) || (cp >= 0xd800 && cp <= 0xdfff)
            || cp > 0x10ffff)
            return 0;
    }
    return 1;
}

/* Every producer agrees on scalar values, shortest-form UTF-8 and the named
 * key range. Empty text on a resolved key is meaningful; an unresolved key
 * has no text until the system map sees the preceding modifiers. */
int input_key_valid(const struct sys_input* r) {
    uint32_t size = r->text_size;
    uint32_t key = r->logical;
    if (r->start != 0 || r->end != 0)
        return 0;
    if (r->kind == SYS_INPUT_MOVE || r->kind == SYS_INPUT_BUTTON || r->kind == SYS_INPUT_WHEEL)
        return size == 0 && (r->pointer_source == 0 || r->pointer_source == SYS_POINTER_TOUCH);
    if (r->kind != SYS_INPUT_KEY)
        return size == 0 && key == 0;
    if (size > SYS_KEY_TEXT_MAX || (size != 0 && (r->value == 0 || key == 0))
        || (key >= 0xd800 && key <= 0xdfff) || key > SYS_KEY_NAMED + 0x2ff)
        return 0;
    return utf8_valid(r->text, size);
}

/* A native mark and a scripted mark have the same checked UTF-8 boundaries.
 * A zero native generation is refused separately by the input port. */
int input_mark_valid(const struct sys_input* r) {
    uint32_t n = r->text_size;
    if (r->code > SYS_INPUT_CANCEL || r->value != 0 || n > SYS_MARK_TEXT_MAX || r->start > r->end
        || r->end > n)
        return 0;
    if (r->code == SYS_INPUT_CANCEL)
        return n == 0 && r->before == 0;
    return (r->start == n || (r->mark[r->start] & 0xc0) != 0x80)
        && (r->end == n || (r->mark[r->end] & 0xc0) != 0x80) && utf8_valid(r->mark, n);
}
