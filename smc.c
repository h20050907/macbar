#include "smc.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <libgen.h>
#include <libproc.h>
#include <unistd.h>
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

static float read_key_float(const char *key_str) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return 0.0f;
    io_connect_t conn = 0;
    if (IOServiceOpen(service, mach_task_self(), 0, &conn) != KERN_SUCCESS) return 0.0f;

    SMCKeyData inData, outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = str_to_fourcc(key_str);
    inData.data8 = 9;
    size_t outSize = sizeof(outData);

    float result = 0.0f;
    if (IOConnectCallStructMethod(conn, 2, &inData, sizeof(inData), &outData, &outSize) == KERN_SUCCESS) {
        uint32_t size = outData.keyInfo.dataSize;
        uint32_t type = outData.keyInfo.dataType;
        if (size > 0) {
            memset(&inData, 0, sizeof(inData));
            inData.key = str_to_fourcc(key_str);
            inData.data8 = 5;
            inData.keyInfo.dataSize = size;
            if (IOConnectCallStructMethod(conn, 2, &inData, sizeof(inData), &outData, &outSize) == KERN_SUCCESS) {
                if (type == str_to_fourcc("flt ") && size >= 4) {
                    memcpy(&result, outData.bytes, 4);
                } else if (type == str_to_fourcc("sp78") && size >= 2) {
                    int16_t raw = (outData.bytes[0] << 8) | outData.bytes[1];
                    result = (float)raw / 256.0f;
                }
            }
        }
    }
    IOServiceClose(conn);
    return result;
}

float read_smc_fan_rpm(void) {
    return read_key_float("F0Ac");
}

float read_smc_cpu_temp(void) {
    float t = read_key_float("Tp09");
    if (t <= 0.0f || t > 115.0f) t = read_key_float("Tp01");
    if (t <= 0.0f || t > 115.0f) t = read_key_float("Te05");
    return t;
}

typedef struct {
    char name[64];
    uint64_t num;
    char val[32];
} DiskItem;

int get_top_procs(int mode, CProcItem items[5]) {
    memset(items, 0, sizeof(CProcItem) * 5);

    // MODE 0: CPU
    if (mode == 0) {
        FILE *fp = popen("ps -axo %cpu,comm -r | head -n 7", "r");
        if (!fp) return 0;
        char line[512];
        if (!fgets(line, sizeof(line), fp)) { pclose(fp); return 0; }
        int count = 0;
        while (fgets(line, sizeof(line), fp) && count < 5) {
            char val_buf[64] = {0}, path_buf[400] = {0};
            if (sscanf(line, "%63s %399[^\n]", val_buf, path_buf) == 2) {
                char *base = basename(path_buf);
                if (strcmp(base, "ps") == 0 || strcmp(base, "head") == 0) continue;
                strncpy(items[count].name, base, 63);
                snprintf(items[count].val, 31, "%s%%", val_buf);
                count++;
            }
        }
        pclose(fp);
        return count;
    }

    // MODE 1: RAM
    if (mode == 1) {
        FILE *fp = popen("ps -axo rss,comm -m | head -n 7", "r");
        if (!fp) return 0;
        char line[512];
        if (!fgets(line, sizeof(line), fp)) { pclose(fp); return 0; }
        int count = 0;
        while (fgets(line, sizeof(line), fp) && count < 5) {
            char val_buf[64] = {0}, path_buf[400] = {0};
            if (sscanf(line, "%63s %399[^\n]", val_buf, path_buf) == 2) {
                char *base = basename(path_buf);
                if (strcmp(base, "ps") == 0 || strcmp(base, "head") == 0) continue;
                strncpy(items[count].name, base, 63);
                double kb = atof(val_buf);
                if (kb >= 1024 * 1024) {
                    snprintf(items[count].val, 31, "%.1f GB", kb / (1024.0 * 1024.0));
                } else {
                    snprintf(items[count].val, 31, "%.0f MB", kb / 1024.0);
                }
                count++;
            }
        }
        pclose(fp);
        return count;
    }

    // MODE 2: GPU (Apple Silicon Metal UserClients)
    if (mode == 2) {
        FILE *fp = popen("ioreg -r -c AGXDeviceUserClient -d 1 2>/dev/null | grep '\"IOUserClientCreator\"' | sed -E 's/.*pid [0-9]+, //; s/\"//g'", "r");
        if (!fp) return 0;
        char line[256];
        int count = 0;
        while (fgets(line, sizeof(line), fp) && count < 5) {
            char *nl = strchr(line, '\n'); if (nl) *nl = 0;
            if (strlen(line) == 0) continue;
            int dup = 0;
            for (int i = 0; i < count; i++) {
                if (strcmp(items[i].name, line) == 0) { dup = 1; break; }
            }
            if (!dup) {
                strncpy(items[count].name, line, 63);
                strncpy(items[count].val, "Metal", 31);
                count++;
            }
        }
        pclose(fp);
        return count;
    }

    // MODE 3: DISK I/O (via proc_pid_rusage)
    if (mode == 3) {
        int num_pids = proc_listallpids(NULL, 0);
        if (num_pids <= 0) return 0;
        pid_t *pids = malloc(sizeof(pid_t) * (num_pids + 64));
        if (!pids) return 0;
        num_pids = proc_listallpids(pids, sizeof(pid_t) * (num_pids + 64));

        DiskItem top[5];
        memset(top, 0, sizeof(top));

        for (int i = 0; i < num_pids; i++) {
            pid_t p = pids[i];
            if (p <= 0) continue;
            struct rusage_info_v4 rusage;
            if (proc_pid_rusage(p, RUSAGE_INFO_V4, (rusage_info_t *)&rusage) == 0) {
                uint64_t totalIO = rusage.ri_diskio_bytesread + rusage.ri_diskio_byteswritten;
                if (totalIO > top[4].num) {
                    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
                    if (proc_pidpath(p, path, sizeof(path)) > 0) {
                        char *name = basename(path);
                        if (strlen(name) == 0 || strcmp(name, "launchd") == 0) continue;

                        int pos = 4;
                        while (pos > 0 && totalIO > top[pos-1].num) {
                            top[pos] = top[pos-1];
                            pos--;
                        }
                        strncpy(top[pos].name, name, 63);
                        top[pos].num = totalIO;
                        if (totalIO >= 1024ULL * 1024 * 1024) {
                            snprintf(top[pos].val, 31, "%.1f GB", (double)totalIO / (1024.0*1024.0*1024.0));
                        } else if (totalIO >= 1024ULL * 1024) {
                            snprintf(top[pos].val, 31, "%.0f MB", (double)totalIO / (1024.0*1024.0));
                        } else {
                            snprintf(top[pos].val, 31, "%.0f KB", (double)totalIO / 1024.0);
                        }
                    }
                }
            }
        }
        free(pids);

        int count = 0;
        for (int i = 0; i < 5; i++) {
            if (top[i].name[0]) {
                strncpy(items[count].name, top[i].name, 63);
                strncpy(items[count].val, top[i].val, 31);
                count++;
            }
        }
        return count;
    }

    // MODE 4: NET (via lsof active connections)
    if (mode == 4) {
        FILE *fp = popen("lsof -i -n -P 2>/dev/null | awk '$1!=\"COMMAND\"{print $1}' | sort | uniq -c | sort -nr | head -n 5", "r");
        if (!fp) return 0;
        char line[256];
        int count = 0;
        while (fgets(line, sizeof(line), fp) && count < 5) {
            int conns = 0;
            char name[64] = {0};
            if (sscanf(line, "%d %63s", &conns, name) == 2) {
                // unescape hex like Codex\x20
                char clean[64] = {0};
                int ci = 0;
                for (int i=0; name[i] && ci < 63; i++) {
                    if (name[i] == '\\' && name[i+1] == 'x' && name[i+2] == '2' && name[i+3] == '0') {
                        clean[ci++] = ' ';
                        i += 3;
                    } else {
                        clean[ci++] = name[i];
                    }
                }
                strncpy(items[count].name, clean, 63);
                snprintf(items[count].val, 31, "%d 連線", conns);
                count++;
            }
        }
        pclose(fp);
        return count;
    }

    return 0;
}
