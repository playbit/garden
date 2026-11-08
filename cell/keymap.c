/* cell/keymap.c: the character of a key for a US layout (docs/m5.md 4 and
 * 5.2). The compositor sends the kernel's KEY_* codes and which modifiers
 * are held; a client that types asks here. Letters, digits, the
 * punctuation of the main block and the space; 0 for a key that is not a
 * character, which the client handles by code: backspace is KEY_BACKSPACE,
 * 14, enter KEY_ENTER, 28. Shift picks the second row; the other
 * modifiers leave the key a non-character, so that a shortcut is never
 * typed. */
#include "cell/cell.h"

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

char cell_key_char(uint32_t code, uint32_t modifiers) {
    if ((modifiers & ~(uint32_t)SCENE_MOD_SHIFT) != 0) {
        return 0;
    }
    if (code == 57) { /* KEY_SPACE */
        return ' ';
    }
    if (code < 2 || code > 53) {
        return 0;
    }
    return (modifiers & SCENE_MOD_SHIFT) != 0 ? shifted[code - 2] : plain[code - 2];
}
