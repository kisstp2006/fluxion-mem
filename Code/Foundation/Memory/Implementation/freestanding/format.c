// SPDX-License-Identifier: MIT OR Apache-2.0
// Formatted text where there is no C library - wasm32-freestanding, a
// browser build - for the sizes and the tracking report: flags `-`, a width
// and a precision (either may be `*`), the lengths `z`, `l` and `ll`, and
// `d i u x s c f %`. Weak, so that a C library linked beside it wins.
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include "stdio.h"

typedef struct sink {
    char *out;
    size_t cap, used;
} sink;
static void put(sink *s, char c) {
    if (s->used + 1 < s->cap)
        s->out[s->used] = c;
    s->used++;
}
static void field(sink *s, const char *text, size_t n, int width, int left) {
    size_t fill = width > 0 && (size_t)width > n ? (size_t)width - n : 0;
    if (!left)
        for (size_t i = 0; i < fill; i++)
            put(s, ' ');
    for (size_t i = 0; i < n; i++)
        put(s, text[i]);
    if (left)
        for (size_t i = 0; i < fill; i++)
            put(s, ' ');
}
// The digits of `value` in `base`, written backwards from `end`.
static char *digits(char *end, uintmax_t value, unsigned base) {
    do
        *--end = "0123456789abcdef"[value % base];
    while (value /= base);
    return end;
}
// `value` with `precision` digits after the point, rounded as a C library
// rounds: by the value the double holds, not by its product with the scale,
// and half way to even. `fma` takes the product with one rounding, so the
// side of a boundary it says is the true one.
static char *fixed(char *end, double value, int precision) {
    double scale = 1;
    for (int i = 0; i < precision; i++)
        scale *= 10;
    int negative = __builtin_signbit(value) != 0;
    if (negative)
        value = -value;
    double whole = __builtin_floor(value * scale);
    if (__builtin_fma(value, scale, -whole) < 0)
        whole -= 1;
    else if (__builtin_fma(value, scale, -(whole + 1)) >= 0)
        whole += 1;
    double past = __builtin_fma(value, scale, -(whole + 0.5));
    uintmax_t rounded = (uintmax_t)whole;
    if (past > 0 || (past == 0 && (rounded & 1)))
        rounded++;
    uintmax_t unit = (uintmax_t)scale;
    char *at = end;
    if (precision > 0) {
        uintmax_t part = rounded % unit;
        for (int i = 0; i < precision; i++, part /= 10)
            *--at = (char)('0' + part % 10);
        *--at = '.';
    }
    at = digits(at, rounded / unit, 10);
    if (negative)
        *--at = '-';
    return at;
}

__attribute__((weak)) int vsnprintf(char *out, size_t cap, const char *format, va_list args) {
    sink s = {out, cap, 0};
    for (const char *f = format; *f; f++) {
        if (*f != '%') {
            put(&s, *f);
            continue;
        }
        f++;
        int left = 0, width = 0, precision = -1, length = 0;
        while (*f == '-') {
            left = 1;
            f++;
        }
        if (*f == '*') {
            width = va_arg(args, int);
            if (width < 0) {
                left = 1;
                width = -width;
            }
            f++;
        } else
            while (*f >= '0' && *f <= '9')
                width = width * 10 + (*f++ - '0');
        if (*f == '.') {
            f++;
            precision = 0;
            if (*f == '*') {
                precision = va_arg(args, int);
                f++;
            } else
                while (*f >= '0' && *f <= '9')
                    precision = precision * 10 + (*f++ - '0');
        }
        if (*f == 'z') {
            length = 'z';
            f++;
        } else if (*f == 'l') {
            length = 'l';
            if (*++f == 'l') {
                length = 'L';
                f++;
            }
        }
        char buffer[400];
        char *end = buffer + sizeof(buffer), *at;
        switch (*f) {
        case 's': {
            const char *text = va_arg(args, const char *);
            if (!text)
                text = "(null)";
            size_t n = 0;
            while (text[n] && (precision < 0 || n < (size_t)precision))
                n++;
            field(&s, text, n, width, left);
            break;
        }
        case 'c':
            buffer[0] = (char)va_arg(args, int);
            field(&s, buffer, 1, width, left);
            break;
        case 'd':
        case 'i': {
            intmax_t value = length == 'z'   ? (intmax_t)va_arg(args, ptrdiff_t)
                             : length == 'l' ? (intmax_t)va_arg(args, long)
                             : length == 'L' ? (intmax_t)va_arg(args, long long)
                                             : (intmax_t)va_arg(args, int);
            at = digits(end, value < 0 ? -(uintmax_t)value : (uintmax_t)value, 10);
            if (value < 0)
                *--at = '-';
            field(&s, at, (size_t)(end - at), width, left);
            break;
        }
        case 'u':
        case 'x': {
            uintmax_t value = length == 'z'   ? (uintmax_t)va_arg(args, size_t)
                              : length == 'l' ? (uintmax_t)va_arg(args, unsigned long)
                              : length == 'L' ? (uintmax_t)va_arg(args, unsigned long long)
                                              : (uintmax_t)va_arg(args, unsigned);
            at = digits(end, value, *f == 'x' ? 16 : 10);
            field(&s, at, (size_t)(end - at), width, left);
            break;
        }
        case 'f': {
            double value = va_arg(args, double);
            if (value != value)
                at = end - 3, at[0] = 'n', at[1] = 'a', at[2] = 'n';
            else if (value > 1.8e19 || value < -1.8e19)
                at = end - 3, at[0] = 'i', at[1] = 'n', at[2] = 'f';
            else
                at = fixed(end, value, precision < 0 ? 6 : precision > 18 ? 18 : precision);
            field(&s, at, (size_t)(end - at), width, left);
            break;
        }
        case '%':
            put(&s, '%');
            break;
        default:
            return -1;
        }
    }
    if (s.cap)
        s.out[s.used < s.cap ? s.used : s.cap - 1] = 0;
    return s.used > INT32_MAX ? -1 : (int)s.used;
}

__attribute__((weak)) int snprintf(char *out, size_t cap, const char *format, ...) {
    va_list args;
    va_start(args, format);
    int n = vsnprintf(out, cap, format, args);
    va_end(args);
    return n;
}
