#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <time.h>

ssize_t mo_shipped(const uint8_t *src, size_t off, size_t len, size_t cnt);
ssize_t mo_fixed(const uint8_t *src, size_t off, size_t len, size_t cnt);
_Bool avx_shipped(void);

typedef ssize_t (*impl_t)(const uint8_t *, size_t, size_t, size_t);

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

/* valid UTF-8, half ASCII letters and half Cyrillic letters, as in the workload messages */
static uint8_t *make_text(size_t n, int cyr_percent) {
  uint8_t *b = malloc(n + 8);
  size_t i = 0;
  unsigned r = 12345;
  while (i < n) {
    r = r * 1103515245 + 12345;
    if ((int)((r >> 16) % 100) < cyr_percent && i + 2 <= n) {
      b[i++] = 0xD0;
      b[i++] = 0xB0 + ((r >> 8) % 16);
    } else {
      b[i++] = 'a' + ((r >> 8) % 26);
    }
  }
  return b;
}

/* a prefix that ends on a character boundary */
static size_t boundary(const uint8_t *b, size_t len) {
  while (len > 0 && (b[len] & 0xC0) == 0x80) len--;
  return len;
}

static volatile ssize_t sink;

static double run_fixed(impl_t f, const uint8_t *b, size_t len, size_t cnt, double min_seconds) {
  long iters = 1;
  for (;;) {
    double t0 = now();
    for (long i = 0; i < iters; i++) sink += f(b, 0, len, cnt);
    double dt = now() - t0;
    if (dt >= min_seconds) return dt * 1e9 / iters;
    iters *= 2;
  }
}

int main(int argc, char **argv) {
  printf("dispatch of the shipped code chooses AVX-512: %s\n", avx_shipped() ? "yes" : "no");
  uint8_t *mixed = make_text(1 << 21, 50);
  uint8_t *ascii = make_text(1 << 21, 0);

  /* check both give the same answers */
  for (size_t len = 0; len < 3000; len += 7) {
    size_t l = boundary(mixed, len);
    for (size_t cnt = 0; cnt < 1200; cnt += 13)
      if (mo_shipped(mixed, 0, l, cnt) != mo_fixed(mixed, 0, l, cnt)) { printf("MISMATCH len %zu cnt %zu\n", l, cnt); return 1; }
  }
  printf("results identical on %d checks\n", (3000 / 7 + 1) * (1200 / 13 + 1));

  printf("\nsingle call, T.length (all characters counted), ns per call (median of 5)\n");
  printf("%-10s %-6s %12s %12s %8s\n", "bytes", "text", "AVX-512 ns", "SSE ns", "ratio");
  size_t sizes[] = {8, 16, 32, 64, 128, 256, 512, 1024, 4096, 16384, 65536, 1 << 20};
  for (unsigned s = 0; s < sizeof sizes / sizeof *sizes; s++) {
    for (int k = 0; k < 2; k++) {
      const uint8_t *b = k ? mixed : ascii;
      size_t len = boundary(b, sizes[s]);
      double a[5], f[5];
      for (int r = 0; r < 5; r++) {
        a[r] = run_fixed(mo_shipped, b, len, (size_t)INT64_MAX, 0.05);
        f[r] = run_fixed(mo_fixed, b, len, (size_t)INT64_MAX, 0.05);
      }
      for (int i = 0; i < 5; i++) for (int j = i + 1; j < 5; j++) {
        if (a[j] < a[i]) { double t = a[i]; a[i] = a[j]; a[j] = t; }
        if (f[j] < f[i]) { double t = f[i]; f[i] = f[j]; f[j] = t; }
      }
      printf("%-10zu %-6s %12.1f %12.1f %8.2f\n", len, k ? "mixed" : "ascii", a[2], f[2], f[2] / a[2]);
    }
  }

  if (argc > 1) {
    FILE *in = fopen(argv[1], "r");
    if (!in) { perror(argv[1]); return 1; }
    size_t cap = 1 << 20, n = 0;
    size_t *lens = malloc(cap * sizeof *lens), *cnts = malloc(cap * sizeof *cnts);
    unsigned long long l, c;
    while (fscanf(in, "%llu %llu", &l, &c) == 2) {
      if (n == cap) { cap *= 2; lens = realloc(lens, cap * sizeof *lens); cnts = realloc(cnts, cap * sizeof *cnts); }
      if (l > (1 << 21) - 8) l = (1 << 21) - 8;
      lens[n] = boundary(mixed, l);
      cnts[n] = c;
      n++;
    }
    printf("\nreplay of %zu recorded calls (recorded lengths and counts, mixed text), whole sequence\n", n);
    double best_a = 1e9, best_f = 1e9;
    for (int r = 0; r < 7; r++) {
      double t0 = now();
      for (size_t i = 0; i < n; i++) sink += mo_shipped(mixed, 0, lens[i], cnts[i]);
      double t1 = now();
      for (size_t i = 0; i < n; i++) sink += mo_fixed(mixed, 0, lens[i], cnts[i]);
      double t2 = now();
      if (t1 - t0 < best_a) best_a = t1 - t0;
      if (t2 - t1 < best_f) best_f = t2 - t1;
    }
    printf("shipped (AVX-512 if chosen): %.3f ms\nfixed (SSE): %.3f ms\ndifference: %.3f ms\n", best_a * 1e3, best_f * 1e3, (best_f - best_a) * 1e3);
  }
  return 0;
}
