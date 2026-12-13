#ifndef WINDOWS_HOST_H
#define WINDOWS_HOST_H

#include <stddef.h>
#include <stdint.h>

// Inputs are NUL-terminated UTF-8. Output functions write to bounded caller
// storage and return zero on failure (including insufficient capacity).
int32_t host_executable(const char *name, char *out, size_t capacity);
int32_t host_executable_path(char *out, size_t capacity);
int32_t host_absolute_path(const char *path, char *out, size_t capacity);
int32_t host_getenv(const char *name, char *out, size_t capacity);
int32_t host_read(const char *path, char *out, size_t capacity);
int32_t host_sha256(const char *path, char *out, size_t capacity);
int32_t host_stage(const char *parent, char *out, size_t capacity);
void host_error(const char *message);
int32_t host_setenv(const char *name, const char *value);
int32_t host_is_file(const char *path);
int32_t host_is_directory(const char *path);
int32_t host_mkdir(const char *path);
int32_t host_copy_file(const char *source, const char *destination);
int32_t host_copy_tree(const char *source, const char *destination);
int32_t host_write(const char *path, const char *text);
int32_t host_publish(const char *source, const char *destination);
void host_remove_stage(const char *path);
void *host_lock(const char *path);
void host_unlock(void *lock);

// packed contains exactly argc NUL-terminated arguments, including argv[0].
// stdout_text may be NULL when the child inherits stdout.
int32_t host_run(int32_t argc, const char *packed, size_t packed_len,
                 char *stdout_text, size_t capacity);

#endif
