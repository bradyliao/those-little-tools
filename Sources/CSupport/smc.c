// Minimal AppleSMC client. Same approach used by smcFanControl, Stats, TG Pro, AlDente, batt.
#include "CSupport.h"
#include <IOKit/IOKitLib.h>
#include <string.h>
#include <pthread.h>

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    UInt16 release;
} SMCKeyData_vers_t;

typedef struct {
    UInt16 version;
    UInt16 length;
    UInt32 cpuPLimit;
    UInt32 gpuPLimit;
    UInt32 memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    UInt32 dataSize;
    UInt32 dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    UInt32 key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    UInt32 data32;
    uint8_t bytes[32];
} SMCKeyData_t;

static io_connect_t g_conn = 0;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;

static UInt32 fourcc(const char *s) {
    return ((UInt32)(uint8_t)s[0] << 24) | ((UInt32)(uint8_t)s[1] << 16) |
           ((UInt32)(uint8_t)s[2] << 8) | (UInt32)(uint8_t)s[3];
}

static void fourcc_to_str(UInt32 v, char out[5]) {
    out[0] = (char)(v >> 24);
    out[1] = (char)(v >> 16);
    out[2] = (char)(v >> 8);
    out[3] = (char)v;
    out[4] = 0;
}

int smc_open(void) {
    pthread_mutex_lock(&g_lock);
    if (g_conn) { pthread_mutex_unlock(&g_lock); return 0; }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) { pthread_mutex_unlock(&g_lock); return 1; }
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &g_conn);
    IOObjectRelease(service);
    pthread_mutex_unlock(&g_lock);
    return kr == KERN_SUCCESS ? 0 : 2;
}

void smc_close(void) {
    pthread_mutex_lock(&g_lock);
    if (g_conn) { IOServiceClose(g_conn); g_conn = 0; }
    pthread_mutex_unlock(&g_lock);
}

static kern_return_t smc_call(SMCKeyData_t *in, SMCKeyData_t *out) {
    size_t outSize = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(g_conn, KERNEL_INDEX_SMC, in, sizeof(SMCKeyData_t), out, &outSize);
}

static int smc_key_info(const char *key, SMCKeyData_keyInfo_t *info) {
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = fourcc(key);
    in.data8 = SMC_CMD_READ_KEYINFO;
    if (smc_call(&in, &out) != KERN_SUCCESS || out.result != 0) return 1;
    *info = out.keyInfo;
    return 0;
}

int smc_read_key(const char *key, uint8_t *bytes, uint32_t *outSize, char outType[5]) {
    if (smc_open() != 0) return 1;
    pthread_mutex_lock(&g_lock);
    SMCKeyData_keyInfo_t info;
    if (smc_key_info(key, &info) != 0) { pthread_mutex_unlock(&g_lock); return 2; }

    SMCKeyData_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = fourcc(key);
    in.keyInfo.dataSize = info.dataSize;
    in.data8 = SMC_CMD_READ_BYTES;
    kern_return_t kr = smc_call(&in, &out);
    pthread_mutex_unlock(&g_lock);
    if (kr != KERN_SUCCESS || out.result != 0) return 3;

    uint32_t size = info.dataSize > 32 ? 32 : info.dataSize;
    memcpy(bytes, out.bytes, size);
    *outSize = size;
    fourcc_to_str(info.dataType, outType);
    return 0;
}

int smc_write_key(const char *key, const uint8_t *bytes, uint32_t size) {
    if (smc_open() != 0) return 1;
    if (size > 32) return 4;
    pthread_mutex_lock(&g_lock);
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = fourcc(key);
    in.data8 = SMC_CMD_WRITE_BYTES;
    in.keyInfo.dataSize = size;
    memcpy(in.bytes, bytes, size);
    kern_return_t kr = smc_call(&in, &out);
    pthread_mutex_unlock(&g_lock);
    if (kr != KERN_SUCCESS) return 2;
    if (out.result != 0) return 3;
    return 0;
}

int smc_key_exists(const char *key) {
    if (smc_open() != 0) return 0;
    pthread_mutex_lock(&g_lock);
    SMCKeyData_keyInfo_t info;
    int ok = smc_key_info(key, &info) == 0 && info.dataSize > 0;
    pthread_mutex_unlock(&g_lock);
    return ok;
}
