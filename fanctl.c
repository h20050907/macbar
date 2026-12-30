#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <IOKit/IOKitLib.h>

typedef struct {
    uint8_t major, minor, build, reserved[1];
    uint16_t release;
} SMCVersion;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimitData;

typedef struct {
    uint32_t dataSize, dataType;
    uint8_t dataAttributes;
} SMCKeyInfoData;

typedef struct {
    uint32_t key;
    SMCVersion vers;
    SMCPLimitData pLimitData;
    SMCKeyInfoData keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData;

static uint32_t str_to_fourcc(const char *s) {
    return (uint32_t)s[0] << 24 | (uint32_t)s[1] << 16 | (uint32_t)s[2] << 8 | (uint32_t)s[3];
}

static io_connect_t get_smc_conn(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0;
    io_connect_t conn = 0;
    if (IOServiceOpen(service, mach_task_self(), 0, &conn) != KERN_SUCCESS) return 0;
    return conn;
}

static int smc_write_key(io_connect_t conn, const char *key_str, const uint8_t *data, uint32_t size) {
    SMCKeyData inData, outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = str_to_fourcc(key_str);
    inData.data8 = 6; // WRITE_BYTES
    inData.keyInfo.dataSize = size;
    memcpy(inData.bytes, data, size);

    size_t outSize = sizeof(outData);
    kern_return_t kr = IOConnectCallStructMethod(conn, 2, &inData, sizeof(inData), &outData, &outSize);
    return (kr == KERN_SUCCESS && outData.result == 0) ? 0 : -1;
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        printf("Usage: fanctl auto | set <RPM>\n");
        return 1;
    }

    io_connect_t conn = get_smc_conn();
    if (!conn) {
        fprintf(stderr, "Failed to connect to AppleSMC\n");
        return 1;
    }

    if (strcmp(argv[1], "auto") == 0) {
        // Set F0Md = 0 (Auto)
        uint8_t mode = 0;
        int res = smc_write_key(conn, "F0Md", &mode, 1);
        IOServiceClose(conn);
        if (res == 0) {
            printf("Fan set to AUTO mode\n");
            return 0;
        } else {
            fprintf(stderr, "Permission denied. Run with sudo/admin.\n");
            return 2;
        }
    } else if (strcmp(argv[1], "set") == 0 && argc >= 3) {
        float targetRpm = (float)atof(argv[2]);
        if (targetRpm < 1500.0f) targetRpm = 1500.0f;
        if (targetRpm > 4500.0f) targetRpm = 4500.0f;

        // 1. Set mode to manual: F0Md = 1
        uint8_t mode = 1;
        int res1 = smc_write_key(conn, "F0Md", &mode, 1);
        if (res1 != 0) {
            IOServiceClose(conn);
            fprintf(stderr, "Permission denied. Run with sudo/admin.\n");
            return 2;
        }

        // 2. Set target RPM: F0Tg = targetRpm (float)
        int res2 = smc_write_key(conn, "F0Tg", (uint8_t *)&targetRpm, 4);
        IOServiceClose(conn);
        if (res2 == 0) {
            printf("Fan speed set to %.0f RPM\n", targetRpm);
            return 0;
        } else {
            fprintf(stderr, "Failed to write target speed.\n");
            return 3;
        }
    }

    IOServiceClose(conn);
    return 1;
}
