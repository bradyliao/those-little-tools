#ifndef CSUPPORT_H
#define CSUPPORT_H

#include <stdint.h>
#include <stddef.h>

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

// ---- Fast directory listing (getattrlistbulk) ----
enum { LT_KIND_FILE = 0, LT_KIND_DIR = 1, LT_KIND_LINK = 2 };
// Called once per entry. `mountPoint` is 1 for a directory that has another volume mounted on it.
typedef void (*lt_dirent_cb)(void *ctx, const char *name, int kind, int mountPoint,
                             int64_t allocSize, uint64_t fileID, uint32_t linkCount);
// Lists one directory (not recursive). `buf` is scratch space (256 KB is plenty).
// Returns 0, or the errno that stopped it (EACCES/EPERM when access is denied).
int lt_read_dir(const char *path, void *ctx, lt_dirent_cb cb, void *buf, size_t bufsize);

// ---- External display DDC/CI (Apple Silicon) ----
// IOAVService is private API in IOKit (used by MonitorControl and others).
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service) CF_RETURNS_RETAINED;
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset,
                                   void *outputBuffer, uint32_t outputBufferSize);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress,
                                    void *inputBuffer, uint32_t inputBufferSize);

#endif
