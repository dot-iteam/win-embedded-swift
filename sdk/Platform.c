// Platform hooks declared by Swift 6.4's EmbeddedRuntime.swift.
#include <windows.h>
#include <bcrypt.h>
#include <errno.h>
#include <limits.h>
#include <malloc.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#pragma comment(lib, "bcrypt.lib")

typedef struct SwiftAllocation {
    void *base;
    size_t size;
} SwiftAllocation;

int _swift_alignedAllocate(void **result, size_t alignment, size_t size) {
    *result = NULL;
    if (alignment == 0 || (alignment & (alignment - 1)) != 0) return EINVAL;
    if (alignment < _Alignof(SwiftAllocation)) alignment = _Alignof(SwiftAllocation);
    size_t overhead = sizeof(SwiftAllocation) + alignment - 1;
    size_t payload = size ? size : 1;
    if (payload > SIZE_MAX - overhead) return ENOMEM;

    void *base = malloc(payload + overhead);
    if (!base) return ENOMEM;
    uintptr_t start = (uintptr_t)base + sizeof(SwiftAllocation);
    uintptr_t address = (start + alignment - 1) & ~(uintptr_t)(alignment - 1);
    SwiftAllocation *header = (SwiftAllocation *)address - 1;
    header->base = base;
    header->size = size;
    *result = (void *)address;
    return 0;
}

void _swift_typedAllocate(void **result, size_t size, size_t alignmentMask, uint64_t typeID) {
    (void)typeID;
    if (alignmentMask == SIZE_MAX) {
        *result = NULL;
        return;
    }
    size_t alignment = alignmentMask + 1;
    if ((alignment & alignmentMask) != 0) {
        *result = NULL;
        return;
    }
    if (alignment < sizeof(void *)) alignment = sizeof(void *);
    _swift_alignedAllocate(result, alignment, size);
}

void _swift_alignedFree(void *pointer, size_t alignment, size_t size) {
    (void)alignment;
    (void)size;
    if (pointer) free(((SwiftAllocation *)pointer - 1)->base);
}

size_t _swift_embedded_allocationSize(const void *pointer) {
    return ((const SwiftAllocation *)pointer - 1)->size;
}

void _swift_generateRandom(unsigned char *buffer, size_t count) {
    while (count) {
        ULONG chunk = count > ULONG_MAX ? ULONG_MAX : (ULONG)count;
        if (BCryptGenRandom(NULL, buffer, chunk, BCRYPT_USE_SYSTEM_PREFERRED_RNG) < 0) abort();
        buffer += chunk;
        count -= chunk;
    }
}

void _swift_generateRandomHashSeed(unsigned char *buffer, size_t count) {
    _swift_generateRandom(buffer, count);
}

int _swift_writeCharToStandardOutput(int byte) {
    return putchar(byte);
}

// The Windows Swift frontend calls external C declarations through COFF import
// pointers. Resolve those pointers to this executable's static implementations.
int (*const __imp__swift_alignedAllocate)(void **, size_t, size_t) = _swift_alignedAllocate;
void (*const __imp__swift_typedAllocate)(void **, size_t, size_t, uint64_t) = _swift_typedAllocate;
void (*const __imp__swift_alignedFree)(void *, size_t, size_t) = _swift_alignedFree;
void (*const __imp__swift_generateRandom)(unsigned char *, size_t) = _swift_generateRandom;
void (*const __imp__swift_generateRandomHashSeed)(unsigned char *, size_t) = _swift_generateRandomHashSeed;
int (*const __imp__swift_writeCharToStandardOutput)(int) = _swift_writeCharToStandardOutput;

size_t (*const __imp__swift_embedded_allocationSize)(const void *) = _swift_embedded_allocationSize;
