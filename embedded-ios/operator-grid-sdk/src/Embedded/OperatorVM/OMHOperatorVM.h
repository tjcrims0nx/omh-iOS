#ifndef OMH_OPERATOR_VM_H
#define OMH_OPERATOR_VM_H
#include <stdint.h>
#include <stddef.h>
// All calls are confined to the owner serial queue. No file paths, sockets,
// RPC hooks or host callbacks enter this VM. The input is an immutable,
// digest-checked, bundled Linux image; all writable guest state is volatile.
typedef struct OMHOperatorVM OMHOperatorVM;
OMHOperatorVM *omh_console_new(const uint8_t *image, size_t size);
int omh_console_step(OMHOperatorVM *vm, uint32_t elapsedMicroseconds);
int omh_console_send(OMHOperatorVM *vm, const uint8_t *input, size_t size);
size_t omh_console_receive(OMHOperatorVM *vm, uint8_t *out, size_t capacity);
void omh_console_free(OMHOperatorVM *vm);
#endif
