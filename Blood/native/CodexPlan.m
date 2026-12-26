#import "CodexPlan.h"
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/syslimits.h> // <limits.h> would find Limits.h on a case-insensitive disk.
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { MAX_OUTPUT = 1024 * 1024 };
// Together these stay under the promised 10 seconds.
static const uint64_t exchange_ns = 8500 * NSEC_PER_MSEC, exit_ns = 1000 * NSEC_PER_MSEC;

static uint64_t clock_ns(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC); }

static id typed(id value, Class type) { return [value isKindOfClass:type] ? value : nil; }

static BOOL absent(id value) { return !value || value == NSNull.null; }

// JSON true and false arrive as NSNumber too, so they need their own check.
static BOOL number(id value, double *out) {
    if (!typed(value, NSNumber.class) || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    *out = [value doubleValue];
    return isfinite(*out);
}

static int neutralDirectory(posix_spawn_file_actions_t *files) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) return posix_spawn_file_actions_addchdir(files, "/");
#endif
#if __MAC_OS_X_VERSION_MIN_REQUIRED < 260000
    return posix_spawn_file_actions_addchdir_np(files, "/");
#else
    return ENOSYS;
#endif
}

static pid_t launch(NSString *home, int input, int output) {
    char user[PATH_MAX];
    if (!home.isAbsolutePath || ![home getFileSystemRepresentation:user maxLength:sizeof user]) return -1;
    NSString *program = nil;
    for (NSString *path in @[[home stringByAppendingPathComponent:@".local/bin/codex"],
                             @"/opt/homebrew/bin/codex", @"/usr/local/bin/codex"]) {
        struct stat info;
        const char *file = path.fileSystemRepresentation;
        if (stat(file, &info) || !S_ISREG(info.st_mode) || access(file, X_OK)) continue;
        program = path;
        break;
    }
    if (!program) return -1;

    char *args[] = {(char *)program.fileSystemRepresentation, "app-server", "--listen", "stdio://", NULL};
    // Built from nothing, so no API key or CODEX_HOME is inherited. The codex on PATH may be
    // a zsh launcher; an empty ZDOTDIR keeps ~/.zshenv from exporting keys back in.
    char *environment[] = {
        (char *)[@"HOME=" stringByAppendingString:@(user)].UTF8String,
        (char *)[@"TMPDIR=" stringByAppendingString:NSTemporaryDirectory()].UTF8String,
        "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "ZDOTDIR=/var/empty", NULL};

    posix_spawn_file_actions_t files;
    posix_spawnattr_t attributes;
    if (posix_spawn_file_actions_init(&files)) return -1;
    pid_t child = -1;
    if (posix_spawnattr_init(&attributes) == 0) {
        // A new session has no terminal to prompt on, and gives us one group to clean up.
        if (posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID) == 0 &&
            neutralDirectory(&files) == 0 &&
            posix_spawn_file_actions_adddup2(&files, input, STDIN_FILENO) == 0 &&
            posix_spawn_file_actions_adddup2(&files, output, STDOUT_FILENO) == 0 &&
            posix_spawn_file_actions_addopen(&files, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0) {
            if (posix_spawn(&child, args[0], &files, &attributes, args, environment)) child = -1;
        }
        posix_spawnattr_destroy(&attributes);
    }
    posix_spawn_file_actions_destroy(&files);
    return child;
}

// Every message is far below PIPE_BUF, so a pipe write is all or nothing.
static BOOL send_text(int fd, const char *text) {
    size_t size = strlen(text);
    ssize_t n;
    do n = write(fd, text, size); while (n < 0 && errno == EINTR);
    return n == (ssize_t)size;
}

// Returns the result object for one request id. Skips notifications, server requests and
// other ids; gives up on an error reply, a broken line, EOF, too much output or the deadline.
static NSDictionary *receive(int fd, double wanted, NSMutableData *data, size_t *start, uint64_t deadline) {
    size_t scanned = *start;
    for (;;) {
        const char *bytes = data.bytes;
        const char *end = scanned < data.length ? memchr(bytes + scanned, '\n', data.length - scanned) : NULL;
        if (end) {
            NSData *line = [data subdataWithRange:NSMakeRange(*start, (size_t)(end - bytes) - *start)];
            *start = scanned = (size_t)(end - bytes) + 1;
            NSDictionary *message = typed([NSJSONSerialization JSONObjectWithData:line options:0 error:nil], NSDictionary.class);
            if (!message) return nil;
            double identity;
            if (message[@"method"] || !number(message[@"id"], &identity) || identity != wanted) {
                if (clock_ns() >= deadline) return nil;
                continue;
            }
            return message[@"error"] ? nil : typed(message[@"result"], NSDictionary.class);
        }
        scanned = data.length;

        uint64_t time = clock_ns();
        if (time >= deadline) return nil;
        struct pollfd output = {fd, POLLIN, 0};
        int ready = poll(&output, 1, (int)((deadline - time) / NSEC_PER_MSEC) + 1);
        if (ready == 0 || (ready < 0 && errno == EINTR)) continue;
        if (ready < 0) return nil;
        char chunk[8192];
        ssize_t n = read(fd, chunk, sizeof chunk);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0 || (size_t)n > MAX_OUTPUT - data.length) return nil;
        [data appendBytes:chunk length:(NSUInteger)n];
    }
}

static NSDictionary *exchange(int input, int output, uint64_t deadline) {
    NSMutableData *data = [NSMutableData data];
    size_t start = 0;
    if (!send_text(input, "{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":"
                          "{\"name\":\"agent-dashboard\",\"version\":\"1\"}}}\n")) return nil;
    if (!receive(output, 1, data, &start, deadline)) return nil;
    if (!send_text(input, "{\"method\":\"initialized\"}\n{\"id\":2,\"method\":\"account/rateLimits/read\"}\n")) return nil;
    return receive(output, 2, data, &start, deadline);
}

// Closing stdin asks Codex to leave. Allow it a moment, then clear whatever is left.
static void finish(pid_t child) {
    uint64_t deadline = clock_ns() + exit_ns;
    while (clock_ns() < deadline) {
        siginfo_t info = {0};
        int result = waitid(P_PID, (id_t)child, &info, WEXITED | WNOHANG | WNOWAIT);
        if (result < 0 ? errno != EINTR : info.si_pid == child) break;
        usleep(10000);
    }
    // The leader is still unreaped, so its group id cannot have been reused.
    kill(-child, SIGKILL);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
    });
}

static NSDictionary *ask(NSString *home) {
    uint64_t deadline = clock_ns() + exchange_ns;
    int input[2], output[2];
    if (pipe(input)) return nil;
    if (pipe(output)) { close(input[0]); close(input[1]); return nil; }
    BOOL ready = fcntl(input[1], F_SETNOSIGPIPE, 1) == 0
        && fcntl(input[1], F_SETFL, O_NONBLOCK) == 0 && fcntl(output[0], F_SETFL, O_NONBLOCK) == 0;
    for (int i = 0; i < 2; i++)
        ready = ready && fcntl(input[i], F_SETFD, FD_CLOEXEC) == 0 && fcntl(output[i], F_SETFD, FD_CLOEXEC) == 0;
    pid_t child = ready ? launch(home, input[0], output[1]) : -1;
    close(input[0]);
    close(output[1]);
    NSDictionary *result = child > 0 ? exchange(input[1], output[0], deadline) : nil;
    close(input[1]);
    close(output[0]);
    if (child > 0) finish(child);
    return result;
}

static void take(id value, int64_t now, LimitSample out[2]) {
    NSDictionary *window = typed(value, NSDictionary.class);
    double percent, minutes, reset = 0;
    if (!number(window[@"windowDurationMins"], &minutes) || (minutes != 300 && minutes != 10080)) return;
    if (!number(window[@"usedPercent"], &percent) || percent < 0 || percent > 100) return;
    // Whole epoch seconds before the year 10000, which also refuses milliseconds.
    id resets = window[@"resetsAt"];
    if (!absent(resets) && (!number(resets, &reset) || reset < 1 || reset > 253402300799 || floor(reset) != reset)) return;
    out[minutes == 10080] = (LimitSample){llround(percent * 100), now, (int64_t)reset};
}

BOOL read_codex_plan(NSString *home, int64_t now, LimitSample out[2]) {
    for (int i = 0; i < 2; i++) out[i] = (LimitSample){-1, 0, 0};
    @autoreleasepool {
        NSDictionary *result = ask(home);
        // The map names every pool. Older servers send only the single view.
        id pools = result[@"rateLimitsByLimitId"];
        if (!absent(pools) && !typed(pools, NSDictionary.class)) return NO;
        id pool = absent(pools) ? result[@"rateLimits"] : pools[@"codex"];
        NSDictionary *plan = typed(pool, NSDictionary.class);
        id name = plan[@"limitId"];
        if (!absent(name) && ![name isEqual:@"codex"]) return NO;
        // Either slot can hold either window; only the duration says which it is.
        take(plan[@"primary"], now, out);
        take(plan[@"secondary"], now, out);
    }
    return out[0].basis_points >= 0 || out[1].basis_points >= 0;
}