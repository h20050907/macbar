#ifndef SMC_H
#define SMC_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char name[64];
    char val[32];
} CProcItem;

float read_smc_fan_rpm(void);
float read_smc_cpu_temp(void);

// mode: 0 = CPU, 1 = RAM, 2 = GPU, 3 = DISK, 4 = NET
int get_top_procs(int mode, CProcItem items[5]);

#ifdef __cplusplus
}
#endif

#endif
