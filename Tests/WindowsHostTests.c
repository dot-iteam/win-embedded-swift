#include <windows.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "WindowsHost.h"

int _swift_alignedAllocate(void **result, size_t alignment, size_t size);
void _swift_typedAllocate(void **result, size_t size, size_t mask, uint64_t type);
void _swift_alignedFree(void *pointer, size_t alignment, size_t size);
size_t _swift_embedded_allocationSize(const void *pointer);

#define REQUIRE(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "line %d: %s\n", __LINE__, #condition); \
        return 1; \
    } \
} while (0)

static int check_allocation_hooks(void) {
    void *pointer = NULL;
    REQUIRE(_swift_alignedAllocate(&pointer, 64, 17) == 0);
    REQUIRE(pointer && (uintptr_t)pointer % 64 == 0);
    REQUIRE(_swift_embedded_allocationSize(pointer) == 17);
    _swift_alignedFree(pointer, 64, 17);

    REQUIRE(_swift_alignedAllocate(&pointer, 8, 0) == 0);
    REQUIRE(pointer && _swift_embedded_allocationSize(pointer) == 0);
    _swift_alignedFree(pointer, 8, 0);

    REQUIRE(_swift_alignedAllocate(&pointer, 3, 17) == EINVAL && pointer == NULL);
    REQUIRE(_swift_alignedAllocate(&pointer, 64, SIZE_MAX) == ENOMEM && pointer == NULL);
    _swift_typedAllocate(&pointer, 17, SIZE_MAX, 0);
    REQUIRE(pointer == NULL);
    _swift_typedAllocate(&pointer, 17, 5, 0);
    REQUIRE(pointer == NULL);
    return 0;
}

int32_t win_embedded_main(int32_t argc, const char **argv) {
    if (argc == 3 && strcmp(argv[1], "--hold-lock") == 0) {
        void *lock = host_lock(argv[2]);
        REQUIRE(lock != NULL);
        puts("locked");
        fflush(stdout);
        REQUIRE(getchar() == '\n');
        host_unlock(lock);
        return 0;
    }

    if (argc == 3 && strcmp(argv[1], "--child") == 0) {
        HANDLE parent_event = (HANDLE)(uintptr_t)_strtoui64(argv[2], NULL, 10);
        REQUIRE(WaitForSingleObject(parent_event, 0) == WAIT_FAILED);
        puts("captured");
        return 0;
    }

    REQUIRE(argc == 2);
    REQUIRE(check_allocation_hooks() == 0);
    char executable[4096];
    char output[4096];
    REQUIRE(host_executable_path(executable, sizeof executable));

    REQUIRE(host_setenv("PATH", ".;;"));
    REQUIRE(!host_executable("host-regression.exe", output, sizeof output));
    REQUIRE(host_executable(".\\host-regression.exe", output, sizeof output));
    REQUIRE(_stricmp(executable, output) == 0);
    REQUIRE(host_setenv("PATH", argv[1]));
    REQUIRE(host_executable("host-regression.exe", output, sizeof output));
    REQUIRE(_stricmp(executable, output) == 0);

    SECURITY_ATTRIBUTES inherit = { sizeof inherit, NULL, TRUE };
    HANDLE event = CreateEventW(&inherit, TRUE, TRUE, NULL);
    REQUIRE(event != NULL);
    char packed[8192];
    int length = snprintf(packed, sizeof packed, "%s%c--child%c%llu", executable, 0, 0,
                          (unsigned long long)(uintptr_t)event);
    if (length < 0 || (size_t)length >= sizeof packed) {
        CloseHandle(event);
        return 1;
    }
    int status = host_run(3, packed, (size_t)length + 1, output, sizeof output);
    CloseHandle(event);
    REQUIRE(status == 0);
    REQUIRE(strcmp(output, "captured\r\n") == 0);

    puts("Windows host regression checks passed.");
    return 0;
}
