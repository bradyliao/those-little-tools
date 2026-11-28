#ifndef CSUPPORT_H
#define CSUPPORT_H

#include <stdint.h>

// ---- SMC (System Management Controller) ----
// Returns 0 on success, non-zero on failure.
int smc_open(void);
void smc_close(void);

// Reads a 4-character key. `bytes` must hold 32 bytes.
// `outSize` receives the data size, `outType` the 4-char type code (e.g. "flt ").
int smc_read_key(const char *key, uint8_t *bytes, uint32_t *outSize, char outType[5]);

// Writes `size` bytes to a key. Requires root for most keys.
int smc_write_key(const char *key, const uint8_t *bytes, uint32_t size);

// Returns 1 if the key exists.
int smc_key_exists(const char *key);

// ---- HID temperature sensors (Apple Silicon) ----
// Fills up to `max` sensors. `names` is max * 64 chars. Returns count.
int hid_read_temperatures(char *names, double *values, int max);

#endif
