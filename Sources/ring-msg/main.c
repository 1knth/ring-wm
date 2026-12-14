// ring-msg: `ring msg` as a program of its own, the way i3-msg is one beside i3.
//
// It does what `ring msg` does, with the same options, output and exit status, and nothing else: no Swift
// runtime, no AppKit, only the C library. `ring` takes about 5 ms to start before it has sent a byte; this
// starts in about 1. For a script, a bar or a hotkey daemon that runs one command per key press, that is most
// of the time the command takes.
//
//     ring-msg [-q] [-v] [-h] [-s <socket>] [-t <type>] [-m] [-r] [<message>...]

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#define USAGE "ring-msg [-q] [-v] [-h] [-s <socket>] [-t <type>] [-m] [-r] [<message>...]"

enum { EXIT_OK = 0, EXIT_FAILED = 1, EXIT_COMMAND_FAILED = 2 };
enum { TYPE_COMMAND = 0, TYPE_SUBSCRIBE = 2 };
// The largest message taken from ring, as in `ring msg` (IPCFraming.defaultMaxPayloadSize).
#define MAX_PAYLOAD ((size_t)16 * 1024 * 1024)

// By wire type.
static const char *const type_names[] = {
    "command", "get_workspaces", "subscribe", "get_outputs", "get_tree", "get_marks", "get_bar_config",
    "get_version", "get_binding_modes", "get_config", "send_tick", "sync", "get_binding_state",
};
// In the order the help lists them.
static const char *const listed_types =
    "command, get_workspaces, get_outputs, get_tree, get_marks, get_bar_config, get_version, get_binding_modes, "
    "get_config, send_tick, subscribe, get_binding_state, sync";
static const char *const event_names = "workspace, output, mode, window, barconfig_update, binding, shutdown, tick";

#pragma mark - Output

static void put(int descriptor, const char *bytes, size_t length)
{
    while (length > 0) {
        ssize_t written = write(descriptor, bytes, length);
        if (written > 0) {
            bytes += written;
            length -= (size_t)written;
        } else if (errno == EINTR) {
            continue;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            // A terminal or pipe that was made non-blocking. Wait until it takes more.
            struct pollfd entry = {.fd = descriptor, .events = POLLOUT};
            poll(&entry, 1, -1);
        } else {
            return;
        }
    }
}

static void out(const char *text) { put(STDOUT_FILENO, text, strlen(text)); }
static void err(const char *text) { put(STDERR_FILENO, text, strlen(text)); }

#pragma mark - Buffers

typedef struct {
    char *bytes;
    size_t length, capacity;
} buffer_t;

static void buffer_append(buffer_t *buffer, const char *bytes, size_t length)
{
    if (buffer->length + length + 1 > buffer->capacity) {
        size_t capacity = buffer->capacity ? buffer->capacity * 2 : 256;
        while (capacity < buffer->length + length + 1) capacity *= 2;
        buffer->bytes = realloc(buffer->bytes, capacity);
        if (!buffer->bytes) exit(EXIT_FAILED);
        buffer->capacity = capacity;
    }
    memcpy(buffer->bytes + buffer->length, bytes, length);
    buffer->length += length;
    buffer->bytes[buffer->length] = 0;
}

static void buffer_byte(buffer_t *buffer, char byte) { buffer_append(buffer, &byte, 1); }

#pragma mark - JSON

// Just enough of a JSON reader to check that a reply is JSON and to pick the members i3-msg reports out of
// the results of a command.
typedef struct {
    const char *at, *end;
} reader_t;

typedef struct {
    bool has_success, success, parse_error, has_input;
    buffer_t input, position, error;
    bool has_error;
} result_t;

static void skip_space(reader_t *reader)
{
    while (reader->at < reader->end && (*reader->at == ' ' || *reader->at == '\t' || *reader->at == '\n' || *reader->at == '\r')) reader->at++;
}

static void append_utf8(buffer_t *text, uint32_t scalar)
{
    if (scalar < 0x80) {
        buffer_byte(text, (char)scalar);
    } else if (scalar < 0x800) {
        buffer_byte(text, (char)(0xC0 | (scalar >> 6)));
        buffer_byte(text, (char)(0x80 | (scalar & 0x3F)));
    } else if (scalar < 0x10000) {
        buffer_byte(text, (char)(0xE0 | (scalar >> 12)));
        buffer_byte(text, (char)(0x80 | ((scalar >> 6) & 0x3F)));
        buffer_byte(text, (char)(0x80 | (scalar & 0x3F)));
    } else {
        buffer_byte(text, (char)(0xF0 | (scalar >> 18)));
        buffer_byte(text, (char)(0x80 | ((scalar >> 12) & 0x3F)));
        buffer_byte(text, (char)(0x80 | ((scalar >> 6) & 0x3F)));
        buffer_byte(text, (char)(0x80 | (scalar & 0x3F)));
    }
}

static bool read_hex4(reader_t *reader, uint32_t *value)
{
    if (reader->end - reader->at < 4) return false;
    uint32_t result = 0;
    for (int i = 0; i < 4; i++) {
        char c = reader->at[i];
        if (!isxdigit((unsigned char)c)) return false;
        result = result * 16 + (uint32_t)(isdigit((unsigned char)c) ? c - '0' : (tolower(c) - 'a' + 10));
    }
    reader->at += 4;
    *value = result;
    return true;
}

/// Reads a string, decoded into `text` when that is given.
static bool read_string(reader_t *reader, buffer_t *text)
{
    if (reader->at >= reader->end || *reader->at != '"') return false;
    reader->at++;
    while (reader->at < reader->end) {
        unsigned char c = (unsigned char)*reader->at++;
        if (c == '"') return true;
        if (c < 0x20) return false;
        if (c != '\\') {
            if (text) buffer_byte(text, (char)c);
            continue;
        }
        if (reader->at >= reader->end) return false;
        char escape = *reader->at++;
        uint32_t scalar;
        switch (escape) {
        case '"': scalar = '"'; break;
        case '\\': scalar = '\\'; break;
        case '/': scalar = '/'; break;
        case 'b': scalar = '\b'; break;
        case 'f': scalar = '\f'; break;
        case 'n': scalar = '\n'; break;
        case 'r': scalar = '\r'; break;
        case 't': scalar = '\t'; break;
        case 'u': {
            if (!read_hex4(reader, &scalar)) return false;
            if (scalar >= 0xD800 && scalar < 0xDC00 && reader->end - reader->at >= 6 && reader->at[0] == '\\' && reader->at[1] == 'u') {
                reader_t ahead = {reader->at + 2, reader->end};
                uint32_t low;
                if (read_hex4(&ahead, &low) && low >= 0xDC00 && low < 0xE000) {
                    scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00);
                    reader->at = ahead.at;
                }
            }
            break;
        }
        default: return false;
        }
        if (text) append_utf8(text, scalar);
    }
    return false;
}

static bool read_value(reader_t *reader, int depth, result_t *result);

static bool read_literal(reader_t *reader, const char *word)
{
    size_t length = strlen(word);
    if ((size_t)(reader->end - reader->at) < length || memcmp(reader->at, word, length) != 0) return false;
    reader->at += length;
    return true;
}

static bool read_number(reader_t *reader)
{
    const char *start = reader->at;
    if (reader->at < reader->end && *reader->at == '-') reader->at++;
    const char *digits = reader->at;
    while (reader->at < reader->end && isdigit((unsigned char)*reader->at)) reader->at++;
    if (reader->at == digits) return false;
    if (reader->at < reader->end && *reader->at == '.') {
        reader->at++;
        digits = reader->at;
        while (reader->at < reader->end && isdigit((unsigned char)*reader->at)) reader->at++;
        if (reader->at == digits) return false;
    }
    if (reader->at < reader->end && (*reader->at == 'e' || *reader->at == 'E')) {
        reader->at++;
        if (reader->at < reader->end && (*reader->at == '+' || *reader->at == '-')) reader->at++;
        digits = reader->at;
        while (reader->at < reader->end && isdigit((unsigned char)*reader->at)) reader->at++;
        if (reader->at == digits) return false;
    }
    return reader->at > start;
}

/// Reads an object. With `result`, notes the members a command's result is reported by.
static bool read_object(reader_t *reader, int depth, result_t *result)
{
    reader->at++;  // {
    skip_space(reader);
    if (reader->at < reader->end && *reader->at == '}') {
        reader->at++;
        return true;
    }
    for (;;) {
        skip_space(reader);
        buffer_t key = {0};
        if (!read_string(reader, &key)) {
            free(key.bytes);
            return false;
        }
        skip_space(reader);
        if (reader->at >= reader->end || *reader->at != ':') {
            free(key.bytes);
            return false;
        }
        reader->at++;
        skip_space(reader);
        const char *name = key.bytes ? key.bytes : "";
        bool ok;
        if (result && (strcmp(name, "success") == 0 || strcmp(name, "parse_error") == 0)
            && reader->at < reader->end && (*reader->at == 't' || *reader->at == 'f')) {
            bool value = *reader->at == 't';
            ok = read_literal(reader, value ? "true" : "false");
            if (strcmp(name, "success") == 0) {
                result->has_success = true;
                result->success = value;
            } else {
                result->parse_error = value;
            }
        } else if (result && (strcmp(name, "input") == 0 || strcmp(name, "errorposition") == 0 || strcmp(name, "error") == 0)) {
            buffer_t *into = strcmp(name, "input") == 0 ? &result->input : strcmp(name, "error") == 0 ? &result->error : &result->position;
            if (strcmp(name, "input") == 0) result->has_input = true;
            if (reader->at < reader->end && *reader->at == '"') {
                into->length = 0;
                ok = read_string(reader, into);
                if (strcmp(name, "error") == 0) result->has_error = true;
            } else {
                ok = read_value(reader, depth + 1, NULL);
            }
        } else {
            ok = read_value(reader, depth + 1, NULL);
        }
        free(key.bytes);
        if (!ok) return false;
        skip_space(reader);
        if (reader->at >= reader->end) return false;
        if (*reader->at == ',') {
            reader->at++;
            continue;
        }
        if (*reader->at == '}') {
            reader->at++;
            return true;
        }
        return false;
    }
}

static bool read_value(reader_t *reader, int depth, result_t *result)
{
    if (depth > 512) return false;
    skip_space(reader);
    if (reader->at >= reader->end) return false;
    switch (*reader->at) {
    case '{': return read_object(reader, depth, result);
    case '[':
        reader->at++;
        skip_space(reader);
        if (reader->at < reader->end && *reader->at == ']') {
            reader->at++;
            return true;
        }
        for (;;) {
            if (!read_value(reader, depth + 1, NULL)) return false;
            skip_space(reader);
            if (reader->at >= reader->end) return false;
            if (*reader->at == ',') {
                reader->at++;
                continue;
            }
            if (*reader->at == ']') {
                reader->at++;
                return true;
            }
            return false;
        }
    case '"': return read_string(reader, NULL);
    case 't': return read_literal(reader, "true");
    case 'f': return read_literal(reader, "false");
    case 'n': return read_literal(reader, "null");
    default: return read_number(reader);
    }
}

static bool is_json(const char *bytes, size_t length)
{
    reader_t reader = {bytes, bytes + length};
    if (!read_value(&reader, 0, NULL)) return false;
    skip_space(&reader);
    return reader.at == reader.end;
}

/// Writes the lines i3-msg prints for one result that failed.
static void report(const result_t *result, bool *failed)
{
    if (result->has_success && result->success) return;
    *failed = true;
    buffer_t lines = {0};
    if (result->parse_error || result->has_input) {
        buffer_append(&lines, "ERROR: Your command: ", 21);
        buffer_append(&lines, result->input.bytes ? result->input.bytes : "", result->input.length);
        buffer_append(&lines, "\nERROR:               ", 22);
        buffer_append(&lines, result->position.bytes ? result->position.bytes : "", result->position.length);
        buffer_byte(&lines, '\n');
    }
    buffer_append(&lines, "ERROR: ", 7);
    if (result->has_error) buffer_append(&lines, result->error.bytes ? result->error.bytes : "", result->error.length);
    else buffer_append(&lines, "unknown error", 13);
    buffer_byte(&lines, '\n');
    put(STDERR_FILENO, lines.bytes, lines.length);
    free(lines.bytes);
}

static void result_free(result_t *result)
{
    free(result->input.bytes);
    free(result->position.bytes);
    free(result->error.bytes);
}

/// Reports the commands of a reply that failed. False when the reply is not JSON.
static bool report_failures(const char *bytes, size_t length, bool *failed)
{
    if (!is_json(bytes, length)) return false;
    reader_t reader = {bytes, bytes + length};
    skip_space(&reader);
    if (reader.at < reader.end && *reader.at == '{') {
        result_t result = {0};
        read_object(&reader, 0, &result);
        report(&result, failed);
        result_free(&result);
    } else if (reader.at < reader.end && *reader.at == '[') {
        reader.at++;
        for (;;) {
            skip_space(&reader);
            if (reader.at >= reader.end || *reader.at == ']') break;
            if (*reader.at == '{') {
                result_t result = {0};
                read_object(&reader, 1, &result);
                report(&result, failed);
                result_free(&result);
            } else {
                read_value(&reader, 1, NULL);
            }
            skip_space(&reader);
            if (reader.at < reader.end && *reader.at == ',') reader.at++;
        }
    }
    return true;
}

/// The `success` member of a reply such as {"success": true}: 1, 0, or -1 when there is none.
static int success_flag(const char *bytes, size_t length)
{
    if (!is_json(bytes, length)) return -1;
    reader_t reader = {bytes, bytes + length};
    skip_space(&reader);
    if (reader.at >= reader.end || *reader.at != '{') return -1;
    result_t result = {0};
    read_object(&reader, 0, &result);
    int flag = result.has_success ? (result.success ? 1 : 0) : -1;
    result_free(&result);
    return flag;
}

/// Re-indents JSON for reading, four spaces a level as i3-msg does. Only the whitespace between tokens changes.
static void pretty(const char *bytes, size_t length, buffer_t *output)
{
    int depth = 0;
    bool in_string = false, escaped = false, just_opened = false;
    for (size_t i = 0; i < length; i++) {
        char byte = bytes[i];
        if (in_string) {
            buffer_byte(output, byte);
            if (escaped) escaped = false;
            else if (byte == '\\') escaped = true;
            else if (byte == '"') in_string = false;
            continue;
        }
        switch (byte) {
        case ' ': case '\t': case '\n': case '\r':
            continue;
        case '}': case ']':
            depth--;
            if (!just_opened) {
                buffer_byte(output, '\n');
                for (int k = 0; k < depth * 4; k++) buffer_byte(output, ' ');
            }
            just_opened = false;
            buffer_byte(output, byte);
            break;
        case ',':
            buffer_byte(output, byte);
            buffer_byte(output, '\n');
            for (int k = 0; k < depth * 4; k++) buffer_byte(output, ' ');
            break;
        case ':':
            buffer_append(output, ": ", 2);
            break;
        default:
            if (just_opened) {
                buffer_byte(output, '\n');
                for (int k = 0; k < depth * 4; k++) buffer_byte(output, ' ');
                just_opened = false;
            }
            buffer_byte(output, byte);
            if (byte == '{' || byte == '[') {
                depth++;
                just_opened = true;
            } else if (byte == '"') {
                in_string = true;
            }
        }
    }
}

static void show(const char *bytes, size_t length, bool raw)
{
    buffer_t output = {0};
    if (!raw && isatty(STDOUT_FILENO) && is_json(bytes, length)) pretty(bytes, length, &output);
    else buffer_append(&output, bytes, length);
    buffer_byte(&output, '\n');
    put(STDOUT_FILENO, output.bytes, output.length);
    free(output.bytes);
}

#pragma mark - The socket

static void default_socket_path(char *path, size_t capacity)
{
    static const char *const variables[] = {"RINGSOCK", "I3SOCK"};
    for (size_t i = 0; i < 2; i++) {
        const char *value = getenv(variables[i]);
        if (value && *value) {
            snprintf(path, capacity, "%s", value);
            return;
        }
    }
    char directory[PATH_MAX] = "/tmp";
    const char *temporary = getenv("TMPDIR");
    if (temporary && *temporary) {
        snprintf(directory, sizeof directory, "%s", temporary);
    } else {
        char system[PATH_MAX];
        size_t length = confstr(_CS_DARWIN_USER_TEMP_DIR, system, sizeof system);
        if (length > 1 && length <= sizeof system) snprintf(directory, sizeof directory, "%s", system);
    }
    size_t length = strlen(directory);
    while (length > 1 && directory[length - 1] == '/') directory[--length] = 0;
    snprintf(path, capacity, "%s/ring-%u/ipc.sock", strcmp(directory, "/") == 0 ? "" : directory, (unsigned)getuid());
}

static bool read_exactly(int descriptor, void *into, size_t length)
{
    char *bytes = into;
    while (length > 0) {
        ssize_t got = read(descriptor, bytes, length);
        if (got > 0) {
            bytes += got;
            length -= (size_t)got;
        } else if (got < 0 && errno == EINTR) {
            continue;
        } else {
            return false;
        }
    }
    return true;
}

/// Reads one message. 1 on success, 0 when the connection closed before a message began, -1 on anything else.
static int read_message(int descriptor, uint32_t *type, buffer_t *payload)
{
    char header[14];
    ssize_t first;
    do {
        first = read(descriptor, header, sizeof header);
    } while (first < 0 && errno == EINTR);
    if (first == 0) return 0;
    if (first < 0) return -1;
    if ((size_t)first < sizeof header && !read_exactly(descriptor, header + first, sizeof header - (size_t)first)) return -1;
    if (memcmp(header, "i3-ipc", 6) != 0) return -1;
    uint32_t wire_length;
    memcpy(&wire_length, header + 6, 4);
    memcpy(type, header + 10, 4);
    // Lengths are counted in size_t from here on: a 32-bit sum wraps around at 4 GiB.
    size_t length = wire_length;
    if (length > MAX_PAYLOAD) {
        char line[128];
        snprintf(line, sizeof line, "ring-msg: IPC: payload of %zu bytes exceeds the limit of %zu bytes\n", length, MAX_PAYLOAD);
        err(line);
        exit(EXIT_FAILED);
    }
    payload->length = 0;
    if (length + 1 > payload->capacity) {
        payload->bytes = realloc(payload->bytes, length + 1);
        if (!payload->bytes) exit(EXIT_FAILED);
        payload->capacity = length + 1;
    }
    if (length > 0 && !read_exactly(descriptor, payload->bytes, length)) return -1;
    payload->length = length;
    payload->bytes[length] = 0;
    return 1;
}

#pragma mark - Arguments

typedef struct {
    bool quiet, monitor, raw;
    const char *socket;
    uint32_t type;
    buffer_t message;
} invocation_t;

static bool is_option(const char *argument)
{
    if (argument[0] != '-' || argument[1] == 0) return false;
    if (isdigit((unsigned char)argument[1])) return false;
    if (argument[1] == '.' && isdigit((unsigned char)argument[2])) return false;
    return true;
}

static bool type_named(const char *name, uint32_t *type)
{
    if (strcasecmp(name, "run_command") == 0) {
        *type = TYPE_COMMAND;
        return true;
    }
    for (uint32_t i = 0; i < sizeof type_names / sizeof *type_names; i++) {
        if (strcasecmp(name, type_names[i]) == 0) {
            *type = i;
            return true;
        }
    }
    return false;
}

/// The version of the app this program is in, read from the bundle's Info.plist beside it.
static void version(char *into, size_t capacity)
{
    snprintf(into, capacity, "dev");
    char path[PATH_MAX], real[PATH_MAX];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) != 0 || !realpath(path, real)) return;
    char *slash = strrchr(real, '/');
    if (!slash) return;
    *slash = 0;
    char plist[PATH_MAX + 32];
    snprintf(plist, sizeof plist, "%s/../Info.plist", real);
    FILE *file = fopen(plist, "r");
    if (!file) return;
    char text[8192];
    size_t length = fread(text, 1, sizeof text - 1, file);
    fclose(file);
    text[length] = 0;
    char *key = strstr(text, "<key>CFBundleShortVersionString</key>");
    char *open = key ? strstr(key, "<string>") : NULL;
    char *close = open ? strstr(open, "</string>") : NULL;
    if (!open || !close || close - open - 8 <= 0 || (size_t)(close - open - 8) >= capacity) return;
    *close = 0;
    if (strcmp(open + 8, "VERSION") != 0) snprintf(into, capacity, "%s", open + 8);
}

static void print_title(void)
{
    char number[64], line[128];
    version(number, sizeof number);
    snprintf(line, sizeof line, "ring-msg %s\n", number);
    out(line);
}

static void print_help(void)
{
    print_title();
    out(USAGE "\n\n"
        "Sends a message to ring over its i3-compatible IPC socket and prints the reply.\n\n"
        "  -q, --quiet            do not print the reply\n"
        "  -v, --version          print the version and exit\n"
        "  -h, --help             print this help and exit\n"
        "  -s, --socket <socket>  the socket to connect to, instead of $RINGSOCK, $I3SOCK or the default\n"
        "  -t, --type <type>      the type of the message (default: command)\n"
        "  -m, --monitor          with -t subscribe, print every event, one per line, until\n"
        "                         the connection closes (without it, exit after the first)\n"
        "  -r, --raw              print replies as received, even on a terminal\n\n"
        "Types: ");
    out(listed_types);
    out("\n\nExit status: 0 on success, 1 if ring cannot be reached or the arguments are wrong,\n"
        "2 if a command failed.\n");
}

static int usage_error(const char *problem)
{
    err("ring-msg: ");
    err(problem);
    err("\nusage: " USAGE "\n");
    return EXIT_FAILED;
}

typedef enum { OPTION_SOCKET, OPTION_TYPE, OPTION_VERSION, OPTION_QUIET, OPTION_MONITOR, OPTION_HELP, OPTION_RAW, OPTION_COUNT } option_t;
static const char *const option_names[OPTION_COUNT] = {"socket", "type", "version", "quiet", "monitor", "help", "raw"};

/// Applies one option. Returns -1 to carry on, or the exit status to stop with.
static int apply(invocation_t *invocation, option_t option, const char *value)
{
    switch (option) {
    case OPTION_QUIET: invocation->quiet = true; break;
    case OPTION_MONITOR: invocation->monitor = true; break;
    case OPTION_RAW: invocation->raw = true; break;
    case OPTION_VERSION: print_title(); return EXIT_OK;
    case OPTION_HELP: print_help(); return EXIT_OK;
    case OPTION_SOCKET: invocation->socket = value; break;
    case OPTION_TYPE:
        if (!type_named(value ? value : "", &invocation->type)) {
            char problem[512];
            snprintf(problem, sizeof problem, "unknown message type \"%s\"\nKnown types: %s", value ? value : "", listed_types);
            return usage_error(problem);
        }
        break;
    default: break;
    }
    return -1;
}

/// Reads the arguments the way i3-msg's getopt_long does: options may be bundled (-qr), come after message
/// words, be spelled out (--type=get_tree) or abbreviated (--ty), and -- ends them. A word such as -10 is part
/// of the message.
static int parse(int argc, char **argv, invocation_t *invocation)
{
    bool ended = false;
    char problem[256];
    for (int index = 1; index < argc; index++) {
        const char *argument = argv[index];
        if (ended || !is_option(argument)) {
            if (invocation->message.length) buffer_byte(&invocation->message, ' ');
            buffer_append(&invocation->message, argument, strlen(argument));
        } else if (strcmp(argument, "--") == 0) {
            ended = true;
        } else if (argument[1] == '-') {
            const char *body = argument + 2;
            const char *separator = strchr(body, '=');
            size_t length = separator ? (size_t)(separator - body) : strlen(body);
            const char *value = separator ? separator + 1 : NULL;
            int match = -1, candidates = 0;
            for (int i = 0; i < OPTION_COUNT; i++) {
                if (strlen(option_names[i]) == length && strncmp(option_names[i], body, length) == 0) {
                    match = i;
                    candidates = 1;
                    break;
                }
            }
            if (match < 0) {
                for (int i = 0; i < OPTION_COUNT; i++) {
                    if (strncmp(option_names[i], body, length) == 0) {
                        match = i;
                        candidates++;
                    }
                }
            }
            if (candidates != 1) {
                snprintf(problem, sizeof problem, "unrecognized option '--%.*s'", (int)length, body);
                return usage_error(problem);
            }
            bool takes_value = match == OPTION_SOCKET || match == OPTION_TYPE;
            if (takes_value && !value) {
                if (index + 1 >= argc) {
                    snprintf(problem, sizeof problem, "option '--%s' requires an argument", option_names[match]);
                    return usage_error(problem);
                }
                value = argv[++index];
            } else if (!takes_value && value) {
                snprintf(problem, sizeof problem, "option '--%s' doesn't allow an argument", option_names[match]);
                return usage_error(problem);
            }
            int stop = apply(invocation, (option_t)match, value);
            if (stop >= 0) return stop;
        } else {
            for (const char *letter = argument + 1; *letter; letter++) {
                int match = -1;
                for (int i = 0; i < OPTION_COUNT; i++) {
                    if (option_names[i][0] == *letter) match = i;
                }
                if (match < 0) {
                    snprintf(problem, sizeof problem, "invalid option -- '%c'", *letter);
                    return usage_error(problem);
                }
                const char *value = NULL;
                if (match == OPTION_SOCKET || match == OPTION_TYPE) {
                    if (letter[1]) {
                        // The rest of the bundle is the value, as in -tget_tree.
                        value = letter + 1;
                    } else if (index + 1 < argc) {
                        value = argv[++index];
                    } else {
                        snprintf(problem, sizeof problem, "option requires an argument -- '%c'", *letter);
                        return usage_error(problem);
                    }
                }
                int stop = apply(invocation, (option_t)match, value);
                if (stop >= 0) return stop;
                if (value) break;
            }
        }
    }
    if (invocation->monitor && invocation->type != TYPE_SUBSCRIBE) {
        return usage_error("The monitor option -m is used with -t SUBSCRIBE exclusively.");
    }
    return -1;
}

#pragma mark - Main

int main(int argc, char **argv)
{
    invocation_t invocation = {0};
    int stop = parse(argc, argv, &invocation);
    if (stop >= 0) return stop;

    char resolved[PATH_MAX];
    const char *path = invocation.socket;
    if (!path) {
        default_socket_path(resolved, sizeof resolved);
        path = resolved;
    }
    char line[PATH_MAX + 128];
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    if (strlen(path) >= sizeof address.sun_path) {
        snprintf(line, sizeof line, "ring-msg: the socket path is too long: %s\n", path);
        err(line);
        return EXIT_FAILED;
    }
    strcpy(address.sun_path, path);
    int descriptor = socket(AF_UNIX, SOCK_STREAM, 0);
    if (descriptor < 0 || connect(descriptor, (struct sockaddr *)&address, sizeof address) != 0) {
        if (errno == ENOENT || errno == ECONNREFUSED) {
            snprintf(line, sizeof line, "ring-msg: ring is not running (nothing is listening on %s)\n", path);
        } else {
            snprintf(line, sizeof line, "ring-msg: cannot connect to %s: %s\n", path, strerror(errno));
        }
        err(line);
        return EXIT_FAILED;
    }

    // One write: the header and the message.
    size_t length = invocation.message.length;
    char *frame = malloc(14 + length);
    if (!frame) return EXIT_FAILED;
    memcpy(frame, "i3-ipc", 6);
    uint32_t wire_length = (uint32_t)length;
    memcpy(frame + 6, &wire_length, 4);
    memcpy(frame + 10, &invocation.type, 4);
    if (length) memcpy(frame + 14, invocation.message.bytes, length);
    put(descriptor, frame, 14 + length);
    free(frame);

    buffer_t reply = {0};
    uint32_t type = 0;
    // Events of an earlier subscription cannot be here, but anything that is not the reply is passed over.
    do {
        if (read_message(descriptor, &type, &reply) != 1) {
            err("ring-msg: IPC: the connection closed before the reply\n");
            return EXIT_FAILED;
        }
    } while (type != invocation.type);

    if (invocation.type == TYPE_COMMAND) {
        bool failed = false;
        if (!report_failures(reply.bytes, reply.length, &failed)) {
            err("ring-msg: IPC: could not parse the JSON reply\n");
            return EXIT_FAILED;
        }
        // One failed command does not mean all of them failed, so the reply is shown either way.
        if (!invocation.quiet) show(reply.bytes, reply.length, invocation.raw);
        return failed ? EXIT_COMMAND_FAILED : EXIT_OK;
    }
    if (invocation.type == TYPE_SUBSCRIBE) {
        if (success_flag(reply.bytes, reply.length) != 1) {
            err("ring-msg: the subscription was rejected: the message must be a JSON array of event names (");
            err(event_names);
            err(")\n");
            return EXIT_FAILED;
        }
        // The reply to the subscription itself is not shown, only the events.
        for (;;) {
            int got = read_message(descriptor, &type, &reply);
            if (got == 0 && invocation.monitor) return EXIT_OK;  // ring closed the connection: monitoring is over
            if (got != 1) {
                err("ring-msg: IPC: the connection closed\n");
                return EXIT_FAILED;
            }
            if (!(type & 0x80000000u)) continue;
            if (!invocation.monitor) {
                if (!invocation.quiet) show(reply.bytes, reply.length, invocation.raw);
                return EXIT_OK;
            }
            if (!invocation.quiet) {
                buffer_byte(&reply, '\n');
                put(STDOUT_FILENO, reply.bytes, reply.length);
            }
        }
    }
    if (!invocation.quiet) show(reply.bytes, reply.length, invocation.raw);
    return EXIT_OK;
}
