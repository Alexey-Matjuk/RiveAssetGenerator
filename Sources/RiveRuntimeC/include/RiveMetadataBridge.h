#ifndef RIVE_METADATA_BRIDGE_H
#define RIVE_METADATA_BRIDGE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Returned buffers are owned by the caller; release them with rive_metadata_free.
typedef struct RiveMetadataResult {
    char* json;
    size_t jsonLength;
    char* error;
} RiveMetadataResult;

RiveMetadataResult rive_metadata_read(const uint8_t* bytes, size_t count);
void rive_metadata_free(char* buffer);
#ifdef __cplusplus
}
#endif
#endif
