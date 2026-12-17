// One-shot, read-only music catalog and thumbnail reader for a previously trusted USB iPod touch.
// No pathname input, pairing API, directory listing or device write operations.
#include <CoreFoundation/CoreFoundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum Status {
    OK = 0, USAGE = 2, NO_FRAMEWORK = 3, NO_TOUCH = 4, MANY_TOUCHES = 5,
    CONNECT_FAILED = 6, NOT_TRUSTED = 7, SESSION_FAILED = 8, AFC_FAILED = 9,
    NO_DATABASE = 10, INVALID_DATABASE = 11, READ_FAILED = 12, OUTPUT_FAILED = 13,
    TIMED_OUT = 14
};
enum {
    MAX_BYTES = 64 * 1024 * 1024, MAX_JPEG = 256 * 1024, MAX_THUMBS = 32,
    AFC_NOT_FOUND = 8, USB_INTERFACE = 1
};

typedef struct {
    uint32_t ids[MAX_THUMBS];
    size_t count;
    bool catalog;
} Request;

// Only canonical, nonzero decimal IDs. Reject signs, padding and repeated IDs.
static bool parseRequest(int argc, char **argv, Request *request) {
    if (argc == 1) return true;
    if (argc == 2 && !strcmp(argv[1], "catalog")) {
        request->catalog = true;
        return true;
    }
    if (argc < 3 || argc > 2 + MAX_THUMBS || strcmp(argv[1], "thumbs")) return false;
    for (int i = 2; i < argc; ++i) {
        const char *p = argv[i];
        if (*p < '1' || *p > '9') return false;
        uint64_t value = 0;
        for (; *p; ++p) {
            if (*p < '0' || *p > '9') return false;
            value = value * 10 + (unsigned)(*p - '0');
            if (value > UINT32_MAX) return false;
        }
        for (size_t j = 0; j < request->count; ++j) {
            if (request->ids[j] == value) return false;
        }
        request->ids[request->count++] = (uint32_t)value;
    }
    return true;
}

static CFArrayRef (*AMDCreateDeviceList)(void);
static unsigned (*AMDeviceUSBProductID)(void *);
static unsigned (*AMDeviceGetInterfaceType)(void *);
static int (*AMDeviceConnect)(void *);
static int (*AMDeviceIsPaired)(void *);
static int (*AMDeviceValidatePairing)(void *);
static int (*AMDeviceStartSession)(void *);
static CFTypeRef (*AMDeviceCopyValue)(void *, CFStringRef, CFStringRef);
static int (*AMDeviceStopSession)(void *);
static int (*AMDeviceDisconnect)(void *);
static int (*AMDeviceStartService)(void *, CFStringRef, int *, void *);
static int (*AFCConnectionOpen)(int, unsigned, void **);
static int (*AFCConnectionClose)(void *);
static int (*AFCFileInfoOpen)(void *, const char *, void **);
static int (*AFCKeyValueRead)(void *, char **, char **);
static int (*AFCKeyValueClose)(void *);
static int (*AFCFileRefOpen)(void *, const char *, uint64_t, uint64_t *);
static int (*AFCFileRefRead)(void *, uint64_t, void *, size_t *);
static int (*AFCFileRefClose)(void *, uint64_t);

static bool loadFramework(void) {
    void *module = dlopen("/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice",
                          RTLD_LAZY | RTLD_LOCAL);
    if (!module) return false;
#define LOAD(symbol) do { symbol = dlsym(module, #symbol); if (!symbol) return false; } while (0)
    LOAD(AMDCreateDeviceList);
    LOAD(AMDeviceUSBProductID);
    LOAD(AMDeviceGetInterfaceType);
    LOAD(AMDeviceConnect);
    LOAD(AMDeviceIsPaired);
    LOAD(AMDeviceValidatePairing);
    LOAD(AMDeviceStartSession);
    // ProductType is optional. Older MobileDevice builds can still read music.
    AMDeviceCopyValue = dlsym(module, "AMDeviceCopyValue");
    LOAD(AMDeviceStopSession);
    LOAD(AMDeviceDisconnect);
    LOAD(AMDeviceStartService);
    LOAD(AFCConnectionOpen);
    LOAD(AFCConnectionClose);
    LOAD(AFCFileInfoOpen);
    LOAD(AFCKeyValueRead);
    LOAD(AFCKeyValueClose);
    LOAD(AFCFileRefOpen);
    LOAD(AFCFileRefRead);
    LOAD(AFCFileRefClose);
#undef LOAD
    return true;
}

static bool isTouch(unsigned product) {
    switch (product) {
        case 0x1291: case 0x1293: case 0x1296: case 0x1299: case 0x129E: case 0x12AA:
            return true;
        default: return false;
    }
}

static int fileSize(void *afc, const char *path, size_t *size) {
    void *info = NULL;
    int status = AFCFileInfoOpen(afc, path, &info);
    if (status == AFC_NOT_FOUND) return NO_DATABASE;
    if (status || !info) return AFC_FAILED;
    bool regular = false;
    size_t bytes = 0;
    char *key = NULL, *value = NULL;
    while (!AFCKeyValueRead(info, &key, &value) && key && value) {
        if (!strcmp(key, "st_ifmt")) regular = !strcmp(value, "S_IFREG");
        if (!strcmp(key, "st_size")) {
            char *end = NULL;
            unsigned long long parsed = strtoull(value, &end, 10);
            if (end != value && !*end && parsed <= MAX_BYTES) bytes = (size_t)parsed;
        }
    }
    AFCKeyValueClose(info);
    if (!regular || bytes < 12) return INVALID_DATABASE;
    *size = bytes;
    return OK;
}

static int readFile(void *afc, const char *path, unsigned char *data, size_t size) {
    uint64_t ref = 0;
    if (AFCFileRefOpen(afc, path, 1, &ref)) return AFC_FAILED; // AFC read-only mode
    size_t offset = 0;
    while (offset < size) {
        size_t requested = size - offset;
        if (requested > 65536) requested = 65536;
        size_t count = requested;
        if (AFCFileRefRead(afc, ref, data + offset, &count) || !count || count > requested) break;
        offset += count;
    }
    int closed = AFCFileRefClose(afc, ref);
    // Keep an incomplete transfer entirely in memory. Publish only after closing the session.
    size_t after = 0;
    if (closed || offset != size || fileSize(afc, path, &after) != OK || after != size) return READ_FAILED;
    return OK;
}

// Only these three ProductTypes share USB product 0x12AA. Nothing else from
// the device is returned in the header, even if the property is malformed.
static unsigned char touchGeneration(void *device) {
    if (!AMDeviceCopyValue) return 0;
    CFTypeRef type = AMDeviceCopyValue(device, NULL, CFSTR("ProductType"));
    if (!type) return 0;
    unsigned char generation = 0;
    if (CFGetTypeID(type) == CFStringGetTypeID()) {
        if (CFEqual(type, CFSTR("iPod5,1"))) generation = 5;
        else if (CFEqual(type, CFSTR("iPod7,1"))) generation = 6;
        else if (CFEqual(type, CFSTR("iPod9,1"))) generation = 7;
    }
    CFRelease(type);
    return generation;
}

static int readIndex(void *afc, unsigned char **output, size_t *length,
                     const unsigned char *header, size_t prefix) {
    const char *path = "/iTunes_Control/iTunes/iTunesCDB";
    size_t size = 0;
    int status = fileSize(afc, path, &size);
    if (status == NO_DATABASE) {
        path = "/iTunes_Control/iTunes/iTunesDB";
        status = fileSize(afc, path, &size);
    }
    if (status) return status;
    unsigned char *data = malloc(size + prefix);
    if (!data) return READ_FAILED;
    if (prefix) memcpy(data, header, prefix);
    status = readFile(afc, path, data + prefix, size);
    if (!status && memcmp(data + prefix, "mhbd", 4)) status = INVALID_DATABASE;
    if (status) {
        free(data);
        return status;
    }
    *output = data;
    *length = size + prefix;
    return OK;
}

// iPod touch names the 176px JPEG using the unpadded hexadecimal bytes of
// SHA-1 over the decimal artwork ID. This is a path convention, not a signature.
static bool thumbnailPath(uint32_t id, char *path, size_t capacity) {
    char decimal[11];
    int length = snprintf(decimal, sizeof(decimal), "%u", (unsigned)id);
    if (length <= 0 || (size_t)length >= sizeof(decimal)) return false;
    unsigned char d[CC_SHA1_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA1(decimal, (CC_LONG)length, d);
#pragma clang diagnostic pop
    int n = snprintf(path, capacity, "/iTunes_Control/iTunes/Artwork/%x/%x%x%x%x%x%x%x%x_24510838.jpg",
                     d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7], d[8]);
    return n > 0 && (size_t)n < capacity;
}

static int readThumbnails(void *afc, const Request *request, unsigned char **output, size_t *length) {
    unsigned char *data = malloc(request->count * (8 + MAX_JPEG));
    if (!data) return READ_FAILED;
    size_t used = 0;
    for (size_t i = 0; i < request->count; ++i) {
        uint32_t id = request->ids[i];
        char path[96];
        size_t size = 0;
        if (!thumbnailPath(id, path, sizeof(path)) || fileSize(afc, path, &size) || size > MAX_JPEG) continue;
        unsigned char *image = data + used + 8;
        if (readFile(afc, path, image, size) || memcmp(image, "\xff\xd8\xff", 3)) continue;
        uint32_t header[] = {CFSwapInt32HostToLittle(id), CFSwapInt32HostToLittle((uint32_t)size)};
        memcpy(data + used, header, sizeof(header));
        used += sizeof(header) + size;
    }
    if (!used) {
        free(data);
        return NO_DATABASE;
    }
    *output = data;
    *length = used;
    return OK;
}

static int readTouch(void *device, const Request *request, unsigned char **output, size_t *length) {
    if (AMDeviceConnect(device)) return CONNECT_FAILED;
    int status = NOT_TRUSTED;
    if (AMDeviceIsPaired(device) != 1 || AMDeviceValidatePairing(device)) goto disconnect;
    status = SESSION_FAILED;
    if (AMDeviceStartSession(device)) goto disconnect;
    const unsigned char *header = NULL;
    size_t prefix = 0;
    unsigned char model[] = {'P','D','T','1',0};
    if (request->catalog) {
        model[4] = touchGeneration(device);
        header = model;
        prefix = sizeof(model);
    }
    status = AFC_FAILED;
    int socket = -1;
    void *afc = NULL;
    if (!AMDeviceStartService(device, CFSTR("com.apple.afc"), &socket, NULL) && socket >= 0 &&
        !AFCConnectionOpen(socket, 0, &afc) && afc) {
        status = request->count ? readThumbnails(afc, request, output, length)
                                : readIndex(afc, output, length, header, prefix);
        AFCConnectionClose(afc);
    } else if (socket >= 0) {
        close(socket);
    }
    AMDeviceStopSession(device);
disconnect:
    AMDeviceDisconnect(device);
    return status;
}

static void timeout(int signalNumber) {
    (void)signalNumber;
    _exit(TIMED_OUT);
}

int main(int argc, char **argv) {
    Request request = {0};
    if (!parseRequest(argc, argv, &request)) return USAGE;
    signal(SIGALRM, timeout);
    signal(SIGPIPE, SIG_IGN);
    alarm(25);
    if (!loadFramework()) return NO_FRAMEWORK;
    unsigned char *data = NULL;
    size_t length = 0;
    int status = NO_TOUCH;
    // The USB notification can precede availability in MobileDevice by a moment.
    // Retry enumeration only. Never retry a failed trust or session check.
    for (int attempt = 0; attempt <= 6; ++attempt) {
        if (attempt) usleep(250000);
        CFArrayRef devices = AMDCreateDeviceList();
        if (!devices) continue;
        void *touch = NULL;
        unsigned product = 0;
        for (CFIndex i = 0; i < CFArrayGetCount(devices); ++i) {
            void *candidate = (void *)CFArrayGetValueAtIndex(devices, i);
            if (!candidate || AMDeviceGetInterfaceType(candidate) != USB_INTERFACE) continue;
            unsigned pid = AMDeviceUSBProductID(candidate);
            if (!isTouch(pid)) continue;
            if (touch) {
                CFRelease(devices);
                return MANY_TOUCHES;
            }
            touch = candidate;
            product = pid;
        }
        if (touch && (!request.catalog || product == 0x12AA))
            status = readTouch(touch, &request, &data, &length);
        CFRelease(devices);
        if (touch) break;
    }
    if (status) return status;
    for (size_t sent = 0; sent < length;) {
        ssize_t n = write(STDOUT_FILENO, data + sent, length - sent);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { status = OUTPUT_FAILED; break; }
        sent += (size_t)n;
    }
    free(data);
    return status;
}
