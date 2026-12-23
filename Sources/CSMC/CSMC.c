#include "CSMC.h"
#include <stddef.h>
#include <string.h>

// AppleSMC user-client packet layout, checked at compile time.
typedef struct {
    uint32_t key;
    uint8_t version[6];
    uint32_t power_limits[4];
    struct { uint32_t size, type; uint8_t attributes; } info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} SMCPacket;

_Static_assert(sizeof(SMCPacket) == 80, "SMC packet size");
_Static_assert(offsetof(SMCPacket, command) == 42, "SMC command offset");
_Static_assert(offsetof(SMCPacket, bytes) == 48, "SMC payload offset");

enum { kSMCSelector = 2, kReadBytes = 5, kWriteBytes = 6, kReadInfo = 9 };

io_connect_t fan_smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return IO_OBJECT_NULL;
    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    return result == KERN_SUCCESS ? connection : IO_OBJECT_NULL;
}

static kern_return_t call(io_connect_t connection, SMCPacket *input, SMCPacket *output, uint8_t *result) {
    memset(output, 0, sizeof(*output));
    size_t size = sizeof(*output);
    kern_return_t error = IOConnectCallStructMethod(connection, kSMCSelector, input, sizeof(*input), output, &size);
    *result = output->result;
    if (error == KERN_SUCCESS && size != sizeof(*output)) return kIOReturnUnderrun;
    return error;
}

kern_return_t fan_smc_read(io_connect_t connection, uint32_t key, FanSMCValue *value, uint8_t *result) {
    SMCPacket input = { .key = key, .command = kReadInfo }, output;
    kern_return_t error = call(connection, &input, &output, result);
    if (error != KERN_SUCCESS || *result != 0) return error;
    if (output.info.size == 0 || output.info.size > sizeof(output.bytes)) return kIOReturnBadArgument;
    value->size = output.info.size;
    value->type = output.info.type;
    value->attributes = output.info.attributes;
    input.info.size = value->size;
    input.command = kReadBytes;
    error = call(connection, &input, &output, result);
    if (error == KERN_SUCCESS && *result == 0) memcpy(value->bytes, output.bytes, value->size);
    return error;
}

kern_return_t fan_smc_write(io_connect_t connection, uint32_t key, FanSMCValue value, uint8_t *result) {
    if (value.size == 0 || value.size > sizeof(value.bytes)) return kIOReturnBadArgument;
    SMCPacket input = { .key = key, .info.size = value.size, .command = kWriteBytes }, output;
    memcpy(input.bytes, value.bytes, value.size);
    return call(connection, &input, &output, result);
}
