// Apple Silicon temperature sensors through the IOHIDEventSystem.
// These functions are exported by IOKit but not in the public headers, so they are
// declared here with private opaque types. Used the same way by Stats and others.
#define LT_NO_DDC
#include "CSupport.h"
#include <CoreFoundation/CoreFoundation.h>
#include <string.h>

typedef const void *TBHIDEventSystemClient;
typedef const void *TBHIDServiceClient;
typedef const void *TBHIDEvent;

extern TBHIDEventSystemClient IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(TBHIDEventSystemClient client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(TBHIDEventSystemClient client);
extern TBHIDEvent IOHIDServiceClientCopyEvent(TBHIDServiceClient service, int64_t type, int32_t options, int64_t timestamp);
extern CFTypeRef IOHIDServiceClientCopyProperty(TBHIDServiceClient service, CFStringRef key);
extern double IOHIDEventGetFloatValue(TBHIDEvent event, int32_t field);

#define kTBHIDEventTypeTemperature 15
#define kTBTemperatureField (kTBHIDEventTypeTemperature << 16)

static TBHIDEventSystemClient g_client = NULL;

int hid_read_temperatures(char *names, double *values, int max) {
    if (!g_client) {
        g_client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if (!g_client) return 0;
        int page = 0xff00, usage = 5; // Apple vendor page, temperature sensor usage
        CFNumberRef p = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
        CFNumberRef u = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
        const void *keys[] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
        const void *vals[] = { p, u };
        CFDictionaryRef match = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 2,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        IOHIDEventSystemClientSetMatching(g_client, match);
        CFRelease(match);
        CFRelease(p);
        CFRelease(u);
    }

    CFArrayRef services = IOHIDEventSystemClientCopyServices(g_client);
    if (!services) return 0;
    int count = 0;
    CFIndex n = CFArrayGetCount(services);
    for (CFIndex i = 0; i < n && count < max; i++) {
        TBHIDServiceClient svc = CFArrayGetValueAtIndex(services, i);
        CFTypeRef nameRef = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
        TBHIDEvent ev = IOHIDServiceClientCopyEvent(svc, kTBHIDEventTypeTemperature, 0, 0);
        if (ev) {
            double t = IOHIDEventGetFloatValue(ev, kTBTemperatureField);
            char *dst = names + (size_t)count * 64;
            dst[0] = 0;
            if (nameRef && CFGetTypeID(nameRef) == CFStringGetTypeID()) {
                CFStringGetCString((CFStringRef)nameRef, dst, 64, kCFStringEncodingUTF8);
            } else {
                strncpy(dst, "Sensor", 64);
            }
            if (t > -50 && t < 150) {
                values[count] = t;
                count++;
            }
            CFRelease(ev);
        }
        if (nameRef) CFRelease(nameRef);
    }
    CFRelease(services);
    return count;
}
