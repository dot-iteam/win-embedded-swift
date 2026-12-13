const std = @import("std");

pub const panic = std.debug.FullPanic(hostPanic);

fn hostPanic(message: []const u8, _: ?usize) noreturn {
    const stderr = GetStdHandle(-12);
    _ = write(stderr, message);
    _ = write(stderr, "\r\n");
    ExitProcess(1);
}

const Handle = ?*anyopaque;
const invalid_handle: Handle = @ptrFromInt(std.math.maxInt(usize));
const capacity_wide = 32768;
const Wide = [capacity_wide]u16;
const absent = 0xffffffff;
const attr_directory = 0x10;
const attr_reparse = 0x400;
const read_access = 0x80000000;
const write_access = 0x40000000;

const FileTime = extern struct { low: u32, high: u32 };
const FindData = extern struct {
    attributes: u32,
    creation: FileTime,
    access: FileTime,
    write: FileTime,
    size_high: u32,
    size_low: u32,
    reserved0: u32,
    reserved1: u32,
    name: [260]u16,
    alternate_name: [14]u16,
};
const Security = extern struct { length: u32, descriptor: ?*anyopaque, inherit: i32 };
const Startup = extern struct {
    size: u32,
    reserved: ?[*]u16,
    desktop: ?[*]u16,
    title: ?[*]u16,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    columns: u32,
    rows: u32,
    fill: u32,
    flags: u32,
    show: u16,
    reserved_length: u16,
    reserved_bytes: ?[*]u8,
    input: Handle,
    output: Handle,
    err: Handle,
};
const ExtendedStartup = extern struct { info: Startup, attributes: ?*anyopaque };
const Process = extern struct { process: Handle, thread: Handle, pid: u32, tid: u32 };

extern "kernel32" fn MultiByteToWideChar(u32, u32, [*]const u8, i32, [*]u16, i32) callconv(.c) i32;
extern "kernel32" fn WideCharToMultiByte(u32, u32, [*]const u16, i32, [*]u8, i32, ?[*]u8, ?*i32) callconv(.c) i32;
extern "kernel32" fn GetCommandLineW() callconv(.c) [*:0]const u16;
extern "kernel32" fn GetFullPathNameW([*:0]const u16, u32, [*]u16, ?*[*]u16) callconv(.c) u32;
extern "kernel32" fn SearchPathW(?[*:0]const u16, [*:0]const u16, ?[*:0]const u16, u32, [*]u16, ?*[*]u16) callconv(.c) u32;
extern "kernel32" fn GetModuleFileNameW(Handle, [*]u16, u32) callconv(.c) u32;
extern "kernel32" fn GetEnvironmentVariableW([*:0]const u16, [*]u16, u32) callconv(.c) u32;
extern "kernel32" fn SetEnvironmentVariableW([*:0]const u16, ?[*:0]const u16) callconv(.c) i32;
extern "kernel32" fn GetFileAttributesW([*:0]const u16) callconv(.c) u32;
extern "kernel32" fn CreateDirectoryW([*:0]const u16, ?*const Security) callconv(.c) i32;
extern "kernel32" fn CopyFileW([*:0]const u16, [*:0]const u16, i32) callconv(.c) i32;
extern "kernel32" fn MoveFileW([*:0]const u16, [*:0]const u16) callconv(.c) i32;
extern "kernel32" fn DeleteFileW([*:0]const u16) callconv(.c) i32;
extern "kernel32" fn RemoveDirectoryW([*:0]const u16) callconv(.c) i32;
extern "kernel32" fn FindFirstFileW([*:0]const u16, *FindData) callconv(.c) Handle;
extern "kernel32" fn FindNextFileW(Handle, *FindData) callconv(.c) i32;
extern "kernel32" fn FindClose(Handle) callconv(.c) i32;
extern "kernel32" fn CreateFileW([*:0]const u16, u32, u32, ?*const Security, u32, u32, Handle) callconv(.c) Handle;
extern "kernel32" fn ReadFile(Handle, [*]u8, u32, *u32, ?*anyopaque) callconv(.c) i32;
extern "kernel32" fn WriteFile(Handle, [*]const u8, u32, *u32, ?*anyopaque) callconv(.c) i32;
extern "kernel32" fn CloseHandle(Handle) callconv(.c) i32;
extern "kernel32" fn GetLastError() callconv(.c) u32;
extern "kernel32" fn ExitProcess(u32) callconv(.c) noreturn;
extern "kernel32" fn GetCurrentProcess() callconv(.c) Handle;
extern "kernel32" fn DuplicateHandle(Handle, Handle, Handle, *Handle, u32, i32, u32) callconv(.c) i32;
extern "kernel32" fn InitializeProcThreadAttributeList(?*anyopaque, u32, u32, *usize) callconv(.c) i32;
extern "kernel32" fn UpdateProcThreadAttribute(*anyopaque, u32, usize, *const anyopaque, usize, ?*anyopaque, ?*usize) callconv(.c) i32;
extern "kernel32" fn DeleteProcThreadAttributeList(*anyopaque) callconv(.c) void;
extern "kernel32" fn GetCurrentProcessId() callconv(.c) u32;
extern "kernel32" fn GetTickCount64() callconv(.c) u64;
extern "kernel32" fn Sleep(u32) callconv(.c) void;
extern "kernel32" fn GetStdHandle(i32) callconv(.c) Handle;
extern "kernel32" fn CreatePipe(*Handle, *Handle, *const Security, u32) callconv(.c) i32;
extern "kernel32" fn SetHandleInformation(Handle, u32, u32) callconv(.c) i32;
extern "kernel32" fn CreateProcessW([*:0]const u16, [*:0]u16, ?*const Security, ?*const Security, i32, u32, ?*anyopaque, ?[*:0]const u16, *Startup, *Process) callconv(.c) i32;
extern "kernel32" fn WaitForSingleObject(Handle, u32) callconv(.c) u32;
extern "kernel32" fn GetExitCodeProcess(Handle, *u32) callconv(.c) i32;
extern fn win_embedded_main(i32, [*]const [*:0]const u8) callconv(.c) i32;

fn valid(handle: Handle) bool {
    return handle != null and handle != invalid_handle;
}

fn toWide(text: []const u8, buffer: *Wide) ?[:0]u16 {
    if (text.len >= capacity_wide * 3) return null;
    if (text.len == 0) {
        buffer[0] = 0;
        return buffer[0..0 :0];
    }
    const count = MultiByteToWideChar(65001, 8, text.ptr, @intCast(text.len), buffer, capacity_wide - 1);
    if (count <= 0) return null;
    const end: usize = @intCast(count);
    buffer[end] = 0;
    return buffer[0..end :0];
}

fn toUTF8(text: []const u16, out: []u8) ?usize {
    if (out.len == 0 or text.len >= capacity_wide) return null;
    if (text.len == 0) {
        out[0] = 0;
        return 0;
    }
    const capacity: i32 = @intCast(@min(out.len - 1, std.math.maxInt(i32)));
    if (capacity == 0) return null;
    const count = WideCharToMultiByte(65001, 128, text.ptr, @intCast(text.len), out.ptr, capacity, null, null);
    if (count <= 0) return null;
    const end: usize = @intCast(count);
    out[end] = 0;
    return end;
}

fn fromPath(path: [*:0]const u8, buffer: *Wide, absolute: *Wide) ?usize {
    const input = toWide(std.mem.span(path), buffer) orelse return null;
    const count = GetFullPathNameW(input.ptr, capacity_wide, absolute, null);
    if (count == 0 or count >= capacity_wide) return null;
    return count;
}

// Win32 file APIs accept extended-length paths with normalized separators.
fn filePath(path: [*:0]const u8, scratch: *Wide, absolute: *Wide) ?usize {
    const length = fromPath(path, scratch, absolute) orelse return null;
    const extended = std.unicode.utf8ToUtf16LeStringLiteral("\\\\?\\");
    const device = std.unicode.utf8ToUtf16LeStringLiteral("\\\\.\\");
    const unc = std.unicode.utf8ToUtf16LeStringLiteral("\\\\");
    const unc_extended = std.unicode.utf8ToUtf16LeStringLiteral("\\\\?\\UNC\\");
    const path_units = absolute[0..length];
    if (std.mem.startsWith(u16, path_units, extended) or std.mem.startsWith(u16, path_units, device)) return length;

    const is_unc = std.mem.startsWith(u16, path_units, unc);
    const prefix: []const u16 = if (is_unc) unc_extended else extended;
    const skip: usize = if (is_unc) unc.len else 0;
    const end = prefix.len + length - skip;
    if (end >= absolute.len) return null;
    std.mem.copyBackwards(u16, absolute[prefix.len .. end + 1], absolute[skip .. length + 1]);
    @memcpy(absolute[0..prefix.len], prefix);
    return end;
}

fn isSeparator(ch: u16) bool {
    return ch == '\\' or ch == '/';
}

fn isAbsolutePath(path: []const u16) bool {
    return (path.len >= 2 and isSeparator(path[0]) and isSeparator(path[1])) or
        (path.len >= 3 and path[1] == ':' and isSeparator(path[2]));
}

pub export fn host_executable(name: [*:0]const u8, out: [*]u8, size: usize) i32 {
    var input: Wide = undefined;
    var path: Wide = undefined;
    const value = toWide(std.mem.span(name), &input) orelse return 0;
    if (value.len == 0) return 0;
    const extension = std.unicode.utf8ToUtf16LeStringLiteral(".exe");

    // Explicit paths may be relative. Only bare names use PATH lookup.
    if (std.mem.indexOfAny(u16, value, &.{ '\\', '/', ':' }) != null) {
        const count = SearchPathW(null, value.ptr, extension, capacity_wide, &path, null);
        if (count == 0 or count >= capacity_wide) return 0;
        return @intFromBool(toUTF8(path[0..count], out[0..size]) != null);
    }

    var search: Wide = undefined;
    const path_key = std.unicode.utf8ToUtf16LeStringLiteral("PATH");
    const length = GetEnvironmentVariableW(path_key, &search, capacity_wide);
    if (length == 0 or length >= capacity_wide) return 0;
    // Ignore empty and relative entries so bare tool names cannot resolve via
    // the current directory through an implicit or relative entry.
    var start: usize = 0;
    while (start < length) {
        var end = start;
        var quoted = false;
        while (end < length) : (end += 1) {
            if (search[end] == ';' and !quoted) break;
            if (search[end] == '"') quoted = !quoted;
        }
        var entry = std.mem.trim(u16, search[start..end], &.{ ' ', '\t' });
        start = end + 1;
        if (entry.len >= 2 and entry[0] == '"' and entry[entry.len - 1] == '"') {
            entry = entry[1 .. entry.len - 1];
        }
        if (!isAbsolutePath(entry)) continue;

        var candidate: Wide = undefined;
        const separator = if (isSeparator(entry[entry.len - 1])) @as(usize, 0) else 1;
        const suffix = if (std.mem.indexOfScalar(u16, value, '.') == null) extension[0..] else &.{};
        const end_name = entry.len + separator + value.len;
        const total = end_name + suffix.len;
        if (total >= candidate.len) continue;
        @memcpy(candidate[0..entry.len], entry);
        if (separator == 1) candidate[entry.len] = '\\';
        @memcpy(candidate[entry.len + separator .. end_name], value);
        @memcpy(candidate[end_name..total], suffix);
        candidate[total] = 0;
        const count = GetFullPathNameW(candidate[0..total :0], capacity_wide, &path, null);
        if (count == 0 or count >= capacity_wide) continue;
        const flags = GetFileAttributesW(path[0..count :0]);
        if (flags != absent and flags & attr_directory == 0) {
            return @intFromBool(toUTF8(path[0..count], out[0..size]) != null);
        }
    }
    return 0;
}

pub export fn host_executable_path(out: [*]u8, size: usize) i32 {
    var path: Wide = undefined;
    const count = GetModuleFileNameW(null, &path, capacity_wide);
    if (count == 0 or count >= capacity_wide) return 0;
    return @intFromBool(toUTF8(path[0..count], out[0..size]) != null);
}

pub export fn host_absolute_path(path: [*:0]const u8, out: [*]u8, size: usize) i32 {
    var input: Wide = undefined;
    var absolute: Wide = undefined;
    const count = fromPath(path, &input, &absolute) orelse return 0;
    return @intFromBool(toUTF8(absolute[0..count], out[0..size]) != null);
}

pub export fn host_getenv(key: [*:0]const u8, out: [*]u8, size: usize) i32 {
    var input: Wide = undefined;
    var value: Wide = undefined;
    const name = toWide(std.mem.span(key), &input) orelse return 0;
    const count = GetEnvironmentVariableW(name.ptr, &value, capacity_wide);
    if (count == 0 or count >= capacity_wide) return 0;
    return @intFromBool(toUTF8(value[0..count], out[0..size]) != null);
}

pub export fn host_setenv(key: [*:0]const u8, value: ?[*:0]const u8) i32 {
    var input: Wide = undefined;
    var data: Wide = undefined;
    const name = toWide(std.mem.span(key), &input) orelse return 0;
    const text = if (value) |string| toWide(std.mem.span(string), &data) orelse return 0 else null;
    return SetEnvironmentVariableW(name.ptr, if (text) |z| z.ptr else null);
}

fn attributes(path: [*:0]const u8) u32 {
    var buffer: Wide = undefined;
    const input = toWide(std.mem.span(path), &buffer) orelse return absent;
    return GetFileAttributesW(input.ptr);
}

pub export fn host_is_file(path: [*:0]const u8) i32 {
    const flags = attributes(path);
    return @intFromBool(flags != absent and flags & attr_directory == 0);
}

pub export fn host_is_directory(path: [*:0]const u8) i32 {
    const flags = attributes(path);
    return @intFromBool(flags != absent and flags & attr_directory != 0);
}

fn isDir(path: [*:0]const u16) bool {
    const flags = GetFileAttributesW(path);
    return flags != absent and flags & attr_directory != 0;
}

pub export fn host_mkdir(path: [*:0]const u8) i32 {
    var input: Wide = undefined;
    var full: Wide = undefined;
    const length = fromPath(path, &input, &full) orelse return 0;
    if (isDir(full[0..length :0])) return 1;
    // Strip the path back to the first existing parent, then create each
    // component on the way back. Never create a drive or UNC share root.
    var start = length;
    while (start > 0) {
        start -= 1;
        if (full[start] != '\\') continue;
        full[start] = 0;
        const exists = isDir(full[0..start :0]);
        full[start] = '\\';
        if (exists) break;
    }
    if (start == 0) return 0;
    var index = start + 1;
    while (index <= length) : (index += 1) {
        if (full[index] != 0 and full[index] != '\\') continue;
        const saved = full[index];
        full[index] = 0;
        const path_part = full[0..index :0];
        const ok = CreateDirectoryW(path_part, null) != 0 or isDir(path_part);
        full[index] = saved;
        if (!ok) return 0;
    }
    return 1;
}

fn open(path: [*:0]const u8, access: u32, share: u32, disposition: u32) Handle {
    var scratch: Wide = undefined;
    var buffer: Wide = undefined;
    const length = filePath(path, &scratch, &buffer) orelse return null;
    return CreateFileW(buffer[0..length :0], access, share, null, disposition, 0x80, null);
}

pub export fn host_read(path: [*:0]const u8, out: [*]u8, size: usize) i32 {
    if (size == 0 or size > std.math.maxInt(u32)) return 0;
    const file = open(path, read_access, 1, 3);
    if (!valid(file)) return 0;
    defer _ = CloseHandle(file);
    const bytes = out[0..size];
    var used: usize = 0;
    while (used < size) {
        var count: u32 = 0;
        if (ReadFile(file, bytes[used..].ptr, @intCast(size - used), &count, null) == 0 or count > size - used) return 0;
        if (count == 0) {
            bytes[used] = 0;
            return 1;
        }
        used += count;
    }
    return 0;
}

fn write(handle: Handle, text: []const u8) bool {
    if (!valid(handle)) return false;
    var position: usize = 0;
    while (position < text.len) {
        const length: u32 = @intCast(@min(text.len - position, std.math.maxInt(u32)));
        var count: u32 = 0;
        if (WriteFile(handle, text[position..].ptr, length, &count, null) == 0 or count == 0 or count > length) return false;
        position += count;
    }
    return true;
}

pub export fn host_write(path: [*:0]const u8, text: [*:0]const u8) i32 {
    const file = open(path, write_access, 0, 2);
    if (!valid(file)) return 0;
    defer _ = CloseHandle(file);
    return @intFromBool(write(file, std.mem.span(text)));
}

pub export fn host_error(message: [*:0]const u8) void {
    const handle = GetStdHandle(-12);
    _ = write(handle, std.mem.span(message));
    _ = write(handle, "\r\n");
}

pub export fn host_sha256(path: [*:0]const u8, out: [*]u8, size: usize) i32 {
    if (size < 65) return 0;
    const file = open(path, read_access, 1, 3);
    if (!valid(file)) return 0;
    defer _ = CloseHandle(file);
    var sha = std.crypto.hash.sha2.Sha256.init(.{});
    var buffer: [16384]u8 = undefined;
    while (true) {
        var count: u32 = 0;
        if (ReadFile(file, &buffer, buffer.len, &count, null) == 0 or count > buffer.len) return 0;
        if (count == 0) break;
        sha.update(buffer[0..count]);
    }
    var digest: [32]u8 = undefined;
    sha.final(&digest);
    const hex = "0123456789abcdef";
    const result = out[0..65];
    for (digest, 0..) |byte, i| {
        result[2 * i] = hex[byte >> 4];
        result[2 * i + 1] = hex[byte & 15];
    }
    result[64] = 0;
    return 1;
}

pub export fn host_stage(parent: [*:0]const u8, out: [*]u8, size: usize) i32 {
    var input: Wide = undefined;
    var path: Wide = undefined;
    var wide_leaf: Wide = undefined;
    const length = fromPath(parent, &input, &path) orelse return 0;
    for (0..32) |attempt| {
        var leaf: [96]u8 = undefined;
        const name = std.fmt.bufPrint(&leaf, "\\.win-embedded-swift-{d}-{d}-{d}", .{
            GetCurrentProcessId(), GetTickCount64(), attempt,
        }) catch return 0;
        const suffix = toWide(name, &wide_leaf) orelse return 0;
        const end = appendPath(&path, length, suffix) orelse return 0;
        // Validate the caller's capacity before creating anything.
        if (toUTF8(path[0..end], out[0..size]) == null) return 0;
        if (CreateDirectoryW(path[0..end :0], null) != 0) return 1;
        if (GetLastError() != 183) return 0;
    }
    return 0;
}

fn appendPath(path: *Wide, start: usize, suffix: []const u16) ?usize {
    if (start >= path.len or suffix.len >= path.len - start) return null;
    const end = start + suffix.len;
    @memcpy(path[start..end], suffix);
    path[end] = 0;
    return end;
}

fn appendChild(path: *Wide, start: usize, name: []const u16) ?usize {
    if (start + 1 >= path.len) return null;
    path[start] = '\\';
    return appendPath(path, start + 1, name);
}

fn walk(source: *Wide, from: usize, destination: ?*Wide, to: usize, depth: usize) bool {
    if (depth == 64) return false;
    const pattern = appendChild(source, from, &.{'*'}) orelse return false;
    defer source[from] = 0;
    var data: FindData = undefined;
    const iterator = FindFirstFileW(source[0..pattern :0], &data);
    if (!valid(iterator)) return GetLastError() == 2;
    defer _ = FindClose(iterator);
    while (true) {
        const name = data.name[0 .. std.mem.indexOfScalar(u16, &data.name, 0) orelse return false];
        const dot = name.len == 1 and name[0] == '.';
        const dotdot = name.len == 2 and name[0] == '.' and name[1] == '.';
        if (!dot and !dotdot) {
            const end = appendChild(source, from, name) orelse return false;
            const is_directory = data.attributes & attr_directory != 0;
            const reparse = data.attributes & attr_reparse != 0;
            if (destination) |dest| {
                const dest_end = appendChild(dest, to, name) orelse return false;
                if (reparse) return false;
                if (is_directory) {
                    if (CreateDirectoryW(dest[0..dest_end :0], null) == 0 or
                        !walk(source, end, destination, dest_end, depth + 1)) return false;
                } else if (CopyFileW(source[0..end :0], dest[0..dest_end :0], 1) == 0) return false;
            } else if (is_directory) {
                if (!reparse and !walk(source, end, null, 0, depth + 1)) return false;
                if (RemoveDirectoryW(source[0..end :0]) == 0) return false;
            } else if (DeleteFileW(source[0..end :0]) == 0) return false;
        }
        if (FindNextFileW(iterator, &data) == 0) return GetLastError() == 18;
    }
}

pub export fn host_copy_file(source: [*:0]const u8, destination: [*:0]const u8) i32 {
    var scratch: Wide = undefined;
    var from_buffer: Wide = undefined;
    var to_buffer: Wide = undefined;
    const from = filePath(source, &scratch, &from_buffer) orelse return 0;
    const to = filePath(destination, &scratch, &to_buffer) orelse return 0;
    return CopyFileW(from_buffer[0..from :0], to_buffer[0..to :0], 1);
}

pub export fn host_copy_tree(source: [*:0]const u8, destination: [*:0]const u8) i32 {
    var scratch: Wide = undefined;
    var from: Wide = undefined;
    var to: Wide = undefined;
    const a = filePath(source, &scratch, &from) orelse return 0;
    const b = filePath(destination, &scratch, &to) orelse return 0;
    return @intFromBool(walk(&from, a, &to, b, 0));
}

pub export fn host_remove_stage(path: [*:0]const u8) void {
    var input: Wide = undefined;
    var full: Wide = undefined;
    const length = filePath(path, &input, &full) orelse return;
    const separator = std.mem.lastIndexOfScalar(u16, full[0..length], '\\') orelse return;
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral(".win-embedded-swift-");
    if (!std.mem.startsWith(u16, full[(separator + 1)..length], prefix)) return;
    const flags = GetFileAttributesW(full[0..length :0]);
    if (flags == absent or flags & attr_reparse != 0 or flags & attr_directory == 0) return;
    if (walk(&full, length, null, 0, 0)) _ = RemoveDirectoryW(full[0..length :0]);
}

pub export fn host_publish(source: [*:0]const u8, destination: [*:0]const u8) i32 {
    var from: Wide = undefined;
    var to: Wide = undefined;
    var scratch: Wide = undefined;
    const a = filePath(source, &scratch, &from) orelse return 0;
    const b = filePath(destination, &scratch, &to) orelse return 0;
    return MoveFileW(from[0..a :0], to[0..b :0]);
}

pub export fn host_lock(path: [*:0]const u8) Handle {
    const deadline = GetTickCount64() + 600000;
    while (GetTickCount64() < deadline) {
        const lock = open(path, read_access | write_access, 0, 4);
        if (valid(lock)) return lock;
        if (GetLastError() != 32) return null;
        Sleep(100);
    }
    return null;
}

pub export fn host_unlock(lock: Handle) void {
    if (valid(lock)) _ = CloseHandle(lock);
}

fn emit(buffer: *Wide, position: *usize, value: u16, repetitions: usize) bool {
    if (repetitions >= buffer.len - position.*) return false;
    @memset(buffer[position.* .. position.* + repetitions], value);
    position.* += repetitions;
    return true;
}

fn quote(line: *Wide, position: *usize, text: []const u16) bool {
    if (!emit(line, position, '"', 1)) return false;
    var i: usize = 0;
    while (true) {
        const begin = i;
        while (i < text.len and text[i] == '\\') : (i += 1) {}
        const count = i - begin;
        const ending = i == text.len;
        const quoted = !ending and text[i] == '"';
        if (!emit(line, position, '\\', if (ending) count * 2 else if (quoted) count * 2 + 1 else count)) return false;
        if (ending) return emit(line, position, '"', 1);
        if (!emit(line, position, text[i], 1)) return false;
        i += 1;
    }
}

fn inheritableStandardHandle(id: i32, access: u32, security: *const Security) Handle {
    const standard = GetStdHandle(id);
    if (valid(standard)) {
        const current = GetCurrentProcess();
        var duplicate: Handle = null;
        if (DuplicateHandle(current, standard, current, &duplicate, 0, 1, 2) != 0) return duplicate;
        return null;
    }
    const nul = std.unicode.utf8ToUtf16LeStringLiteral("NUL");
    return CreateFileW(nul, access, 3, security, 3, 0x80, null);
}

pub export fn host_run(argc: i32, packed_args: [*]const u8, length: usize, stdout: ?[*]u8, output_size: usize) i32 {
    if (argc <= 0 or (stdout != null and output_size == 0)) return 1;
    const arguments = packed_args[0..length];
    const first = std.mem.indexOfScalar(u8, arguments, 0) orelse return 1;
    var app: Wide = undefined;
    var argument: Wide = undefined;
    var line: Wide = undefined;
    const application = toWide(arguments[0..first], &app) orelse return 1;
    var cursor: usize = 0;
    var position: usize = 0;
    for (0..@intCast(argc)) |index| {
        if (cursor >= arguments.len) return 1;
        const count = std.mem.indexOfScalar(u8, arguments[cursor..], 0) orelse return 1;
        const text = toWide(arguments[cursor .. cursor + count], &argument) orelse return 1;
        if (index > 0 and !emit(&line, &position, ' ', 1)) return 1;
        if (!quote(&line, &position, text)) return 1;
        cursor += count + 1;
    }
    if (cursor != length) return 1;
    line[position] = 0;

    var startup = std.mem.zeroes(ExtendedStartup);
    startup.info.size = @sizeOf(Startup);
    var process = std.mem.zeroes(Process);
    var read_end: Handle = null;
    var write_end: Handle = null;
    var input: Handle = null;
    var stderr: Handle = null;
    defer for ([_]Handle{ read_end, write_end, input, stderr }) |handle| {
        if (valid(handle)) _ = CloseHandle(handle);
    };

    // Allow only the child's three standard handles across the process boundary.
    var attribute_storage: [512]u8 align(@alignOf(usize)) = undefined;
    var handles: [3]Handle = undefined;
    var creation_flags: u32 = 0;
    defer if (startup.attributes) |list| DeleteProcThreadAttributeList(list);
    if (stdout != null) {
        const security = Security{ .length = @sizeOf(Security), .descriptor = null, .inherit = 1 };
        if (CreatePipe(&read_end, &write_end, &security, 0) == 0 or SetHandleInformation(read_end, 1, 0) == 0) return 1;
        input = inheritableStandardHandle(-10, read_access, &security);
        stderr = inheritableStandardHandle(-12, write_access, &security);
        if (!valid(input) or !valid(stderr)) return 1;

        var required: usize = 0;
        _ = InitializeProcThreadAttributeList(null, 1, 0, &required);
        if (required == 0 or required > attribute_storage.len) return 1;
        if (InitializeProcThreadAttributeList(&attribute_storage, 1, 0, &required) == 0) return 1;
        startup.attributes = &attribute_storage;
        handles = .{ input, write_end, stderr };
        // PROC_THREAD_ATTRIBUTE_HANDLE_LIST
        if (UpdateProcThreadAttribute(&attribute_storage, 0, 0x00020002, @ptrCast(&handles), @sizeOf(@TypeOf(handles)), null, null) == 0) return 1;
        startup.info.size = @sizeOf(ExtendedStartup);
        startup.info.flags = 0x100; // STARTF_USESTDHANDLES
        startup.info.input = input;
        startup.info.output = write_end;
        startup.info.err = stderr;
        creation_flags = 0x00080000; // EXTENDED_STARTUPINFO_PRESENT
    }
    if (CreateProcessW(application.ptr, line[0..position :0], null, null, @intFromBool(stdout != null), creation_flags, null, null, &startup.info, &process) == 0) {
        var diagnostic: [96]u8 = undefined;
        if (std.fmt.bufPrintZ(&diagnostic, "Cannot start child process (Windows error {d}).", .{GetLastError()})) |message| {
            host_error(message.ptr);
        } else |_| {}
        return 1;
    }
    defer _ = CloseHandle(process.thread);
    defer _ = CloseHandle(process.process);

    var overflow = false;
    var capture_failed = false;
    if (stdout) |output| {
        _ = CloseHandle(write_end);
        write_end = null;
        var used: usize = 0;
        var chunk: [4096]u8 = undefined;
        while (true) {
            var count: u32 = 0;
            if (ReadFile(read_end, &chunk, chunk.len, &count, null) == 0) {
                capture_failed = GetLastError() != 109; // ERROR_BROKEN_PIPE is EOF.
                break;
            }
            if (count == 0) break;
            if (count > chunk.len or count >= output_size - used) {
                overflow = true;
            } else if (!overflow) {
                @memcpy(output[used .. used + count], chunk[0..count]);
                used += count;
            }
        }
        output[used] = 0;
        _ = CloseHandle(read_end);
        read_end = null;
    }
    if (WaitForSingleObject(process.process, 0xffffffff) != 0) return 1;
    var status: u32 = 1;
    if (GetExitCodeProcess(process.process, &status) == 0) return 1;
    if (capture_failed and status == 0) {
        host_error("Could not read child output.");
        return 1;
    }
    if (overflow and status == 0) {
        host_error("Child output exceeded the caller's capture buffer.");
        return 1;
    }
    return @bitCast(status);
}

fn white(value: u16) bool {
    return value == ' ' or value == '\t';
}

// GetCommandLineW borrows OS-owned text. Parse CRT-compatible quoting into
// stack storage instead of calling CommandLineToArgvW, which allocates.
comptime {
    @export(&hostMain, .{ .name = "main" });
}

fn hostMain() callconv(.c) i32 {
    const command = std.mem.span(GetCommandLineW());
    if (command.len >= capacity_wide) return 1;
    var argument: Wide = undefined;
    var storage: [capacity_wide * 3]u8 = undefined;
    var pointers: [capacity_wide / 2 + 1][*:0]const u8 = undefined;
    var count: usize = 0;
    var used: usize = 0;
    var i: usize = 0;
    while (i < command.len) {
        while (i < command.len and white(command[i])) : (i += 1) {}
        if (i == command.len) break;
        if (count == pointers.len) return 1;
        var quoted = false;
        var end: usize = 0;
        while (i < command.len and (quoted or !white(command[i]))) {
            const from = i;
            if (count > 0) {
                while (i < command.len and command[i] == '\\') : (i += 1) {}
            }
            const slashes = i - from;
            if (i < command.len and command[i] == '"') {
                if (!emit(&argument, &end, '\\', slashes / 2)) return 1;
                i += 1;
                if (slashes % 2 != 0) {
                    if (!emit(&argument, &end, '"', 1)) return 1;
                } else if (count > 0 and quoted and i < command.len and command[i] == '"') {
                    if (!emit(&argument, &end, '"', 1)) return 1;
                    i += 1;
                } else {
                    quoted = !quoted;
                }
            } else {
                if (!emit(&argument, &end, '\\', slashes)) return 1;
                if (i == command.len or (!quoted and white(command[i]))) break;
                if (!emit(&argument, &end, command[i], 1)) return 1;
                i += 1;
            }
        }
        const bytes = toUTF8(argument[0..end], storage[used..]) orelse return 1;
        pointers[count] = storage[used .. used + bytes :0];
        used += bytes + 1;
        count += 1;
    }
    if (count == 0) return 1;
    return win_embedded_main(@intCast(count), &pointers);
}
