#ifndef CSMC_H
#define CSMC_H
#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include "SessionSocket.h"

typedef struct {
    uint32_t size;
    uint32_t type;
    uint8_t attributes;
    uint8_t bytes[32];
} FanSMCValue;

io_connect_t fan_smc_open(void);
kern_return_t fan_smc_read(io_connect_t connection, uint32_t key, FanSMCValue *value, uint8_t *result);
kern_return_t fan_smc_write(io_connect_t connection, uint32_t key, FanSMCValue value, uint8_t *result);
#endif
