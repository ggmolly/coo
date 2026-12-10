// what phigrospp.h asks of android outside the game: its logs go nowhere
#pragma once
#include <stddef.h>
#define ANDROID_LOG_INFO 4
#define ANDROID_LOG_ERROR 6
static inline int __android_log_print(int priority, const char *tag, const char *format, ...) {
  (void)priority, (void)tag, (void)format;
  return 0;
}

// zig's libc measures the whole text before it spans it, which makes phc.c's read_number quadratic over a chart
// (5 s for 800 KB). this one stops where the span does, as bionic's does. phc.c includes <string.h> before this
static inline size_t plua_strspn(const char *text, const char *set) {
  size_t n = 0;
  while (text[n]) {
    const char *c = set;
    while (*c && *c != text[n]) c++;
    if (!*c) break;
    n++;
  }
  return n;
}
#define strspn plua_strspn
