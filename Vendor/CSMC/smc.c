// Reads one AppleSMC key — the struct layout the SMC user client expects
// (see 02.research/mac-token-menubar/probes/smc.c, where it was verified).
#include <string.h>
#include <IOKit/IOKitLib.h>
#include "CSMC.h"

typedef struct { char major, minor, build, reserved; unsigned short release; } Version;
typedef struct { unsigned short version, length; unsigned int cpu, gpu, mem; } PowerLimit;
typedef struct { unsigned int size, type; unsigned char attributes; } KeyInfo;
typedef struct {
    unsigned int key; Version version; PowerLimit limit; KeyInfo info;
    unsigned char result, status, command; unsigned int data32; unsigned char bytes[32];
} KeyData;

static io_connect_t connection = 0;

static unsigned int fourcc(const char *s) {
    unsigned int r = 0;
    for (int i = 0; i < 4; i++) r = (r << 8) | (unsigned char)s[i];
    return r;
}

static int call(KeyData *in, KeyData *out) {
    size_t size = sizeof(KeyData);
    return IOConnectCallStructMethod(connection, 2, in, sizeof(KeyData), out, &size) == KERN_SUCCESS && out->result == 0;
}

double liang_smc_temperature(const char *key) {
    if (connection == 0) {
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (service == 0 || IOServiceOpen(service, mach_task_self(), 0, &connection) != KERN_SUCCESS) {
            connection = 0;
            return -999;
        }
        IOObjectRelease(service);
    }
    KeyData in, info, out;
    memset(&in, 0, sizeof in); memset(&info, 0, sizeof info); memset(&out, 0, sizeof out);
    in.key = fourcc(key);
    in.command = 9;  // read key info
    if (!call(&in, &info)) return -999;
    in.info = info.info;
    in.command = 5;  // read bytes
    if (!call(&in, &out)) return -999;
    if (info.info.type == fourcc("sp78")) return (short)((out.bytes[0] << 8) | out.bytes[1]) / 256.0;
    if (info.info.type == fourcc("flt ")) { float f; memcpy(&f, out.bytes, 4); return f; }
    return -999;
}
