/* lang/num.h: the app language's decimal numbers, read and written by its
 * own code (lang/num.c), so that a decimal literal means one double and a
 * double is one C text whichever C library the compiler runs on, the Mac's
 * or none in a cell (docs/source_plan.md G1). */
#ifndef LANG_NUM_H
#define LANG_NUM_H

#include <stdint.h>

/* The bytes num_g17 writes at most, its NUL included: a sign, 17 digits, a
 * point, "e-" and three digits of exponent are 24. */
#define NUM_G17_MAX 32u

/* The double nearest the decimal text s of len bytes, ties to even, which is
 * what strtod gives the same text: infinity above the largest double, zero
 * below half the smallest, a subnormal exact. The text is a decimal
 * literal's token (lang/lex.c): digits, maybe a point and more digits. It
 * ends at its len-th byte or at the first that is neither a digit nor its
 * first point, as strtod's does. */
double num_parse(const char* s, uint32_t len);

/* As num_parse, rounded directly to binary32. */
float num_parse32(const char* s, uint32_t len);

/* v as the bytes snprintf(out, NUM_G17_MAX, "%.17g", v) writes on the Mac,
 * NUL-terminated in out, which holds NUM_G17_MAX bytes; the length without
 * the NUL. The 17 digits are the exact value's, rounded half to even. Every
 * NaN is "nan", whatever its sign, as Apple's libc writes it. */
uint32_t num_g17(double v, char* out);

/* As num_g17 with few digits that still mean v: the fewest whose nearest
 * decimal reads back as it. When single is not zero, v is the nearest
 * binary32, so every double that rounds to one has the same text. */
uint32_t num_shortest(double v, int single, char* out);

/* C's fmod: x - n*y for the integer n of x/y truncated toward zero, which
 * is exact, with x's sign. A NaN operand is the result, made quiet, in the
 * order of Arm's floating point: a signaling x, a signaling y, a quiet x,
 * a quiet y; a zero y or an infinite x gives the quiet NaN with no payload.
 * Those are the NaNs Apple's libc gives. */
double num_fmod(double x, double y);

#endif
