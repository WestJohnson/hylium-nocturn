#import "WatchTransport.h"

#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static const NSUInteger outputLimit = 131072;
static NSString *const timedOut = @"SSH request timed out.";

BOOL watchValidAlias(NSString *alias) {
    if (![alias isKindOfClass:NSString.class] || alias.length == 0 || alias.length > 63) return NO;
    for (NSUInteger i = 0; i < alias.length; i++) {
        unichar c = [alias characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) continue;
        if (i == 0 || (c != '.' && c != '_' && c != '-')) return NO;
    }
    return YES;
}

static pid_t launchSSH(NSString *alias, int input, int output) {
#ifdef WATCH_TEST
    NSURL *program = NSBundle.mainBundle.executableURL;
#else
    NSURL *program = [NSURL fileURLWithPath:@"/usr/bin/ssh" isDirectory:NO];
#endif
    if (!program) return -1;

    // Keep trusted Host/HostName, User, Port and IdentityFile settings. Never
    // interpolate the alias or the local script path into the remote command.
    char *args[] = {
        (char *)program.fileSystemRepresentation, "-T",
        "-oBatchMode=yes", "-oConnectTimeout=7", "-oConnectionAttempts=1",
        "-oStrictHostKeyChecking=yes", "-oUpdateHostKeys=no", "-oCheckHostIP=no",
        "-oVerifyHostKeyDNS=no", "-oKnownHostsCommand=none",
        "-oForwardAgent=no", "-oForwardX11=no", "-oClearAllForwardings=yes", "-oTunnel=no",
        "-oControlMaster=no", "-oControlPath=none", "-oControlPersist=no",
        "-oPasswordAuthentication=no", "-oKbdInteractiveAuthentication=no",
        "-oPreferredAuthentications=publickey", "-oNumberOfPasswordPrompts=0",
        "-oAddKeysToAgent=no", "-oPermitLocalCommand=no", "-oProxyCommand=none",
        "-oForkAfterAuthentication=no", "-oStdinNull=no", "-oSessionType=default",
        "--", (char *)alias.UTF8String, "python3 -I -B -", NULL
    };
    char *environment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", "SSH_ASKPASS_REQUIRE=never", NULL};

    posix_spawn_file_actions_t files;
    posix_spawnattr_t attributes;
    if (posix_spawn_file_actions_init(&files)) return -1;
    pid_t child = -1;
    if (posix_spawnattr_init(&attributes) == 0) {
        if (posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID) == 0 &&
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

static NSString *readOutput(int fd, NSMutableData *data, uint64_t deadline) {
    struct pollfd output = {fd, POLLIN, 0};
    uint8_t bytes[8192];
    for (;;) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now >= deadline) return timedOut;
        int ms = (int)((deadline - now) / NSEC_PER_MSEC) + 1;
        int ready = poll(&output, 1, MIN(ms, 250));
        if (ready == 0 || (ready < 0 && errno == EINTR)) continue;
        if (ready < 0) return @"Could not read SSH output.";

        // Read at most one byte past the limit to distinguish overflow from EOF.
        ssize_t n = read(fd, bytes, MIN(sizeof bytes, outputLimit - data.length + 1));
        if (n == 0) return nil;
        if (n < 0) {
            if (errno == EAGAIN || errno == EINTR) continue;
            return @"Could not read SSH output.";
        }
        if ((NSUInteger)n > outputLimit - data.length) return @"SSH output too large.";
        [data appendBytes:bytes length:(NSUInteger)n];
    }
}

static NSString *finishChild(pid_t child, uint64_t deadline, NSString *failure) {
    // EOF is not an exit. Keep the same absolute deadline for both waits.
    for (;;) {
        int status;
        pid_t result = waitpid(child, &status, WNOHANG);
        if (result < 0 && errno == EINTR) continue;
        if (result != 0) {
            if (failure) return failure;
            if (result < 0 || !WIFEXITED(status) || WEXITSTATUS(status)) return @"SSH command failed.";
            return nil;
        }
        if (failure || clock_gettime_nsec_np(CLOCK_MONOTONIC) >= deadline) {
            // Only signal our own still-unreaped child. Never signal a group,
            // cache the PID in a timer, or block the caller on post-kill reaping.
            kill(child, SIGKILL);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
            });
            return failure ?: timedOut;
        }
        usleep(10000);
    }
}

NSData *watchFetch(NSString *alias, NSString *scriptPath, NSString **issue) {
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 10 * NSEC_PER_SEC;
    alias = [alias copy];
    if (!watchValidAlias(alias)) {
        if (issue) *issue = @"Invalid SSH alias.";
        return nil;
    }

    // A regular file as stdin needs no writer, even if SSH never reads a byte.
    // O_NONBLOCK also prevents a substituted FIFO from hanging open().
    const char *path = scriptPath.fileSystemRepresentation;
    int input = path ? open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW | O_NOCTTY) : -1;
    struct stat info;
    if (input < 0 || fstat(input, &info) || !S_ISREG(info.st_mode)) {
        if (input >= 0) close(input);
        if (issue) *issue = @"Collector script unavailable.";
        return nil;
    }

    int output[2];
    pid_t child = -1;
    if (pipe(output) == 0) {
        if (fcntl(output[0], F_SETFD, FD_CLOEXEC) == 0 && fcntl(output[1], F_SETFD, FD_CLOEXEC) == 0 &&
            fcntl(output[0], F_SETFL, O_NONBLOCK) == 0) {
            child = launchSSH(alias, input, output[1]);
        }
        close(output[1]);
        if (child <= 0) close(output[0]);
    }
    close(input);
    if (child <= 0) {
        if (issue) *issue = @"Could not start SSH.";
        return nil;
    }

    NSMutableData *data = [NSMutableData data];
    NSString *failure = readOutput(output[0], data, deadline);
    close(output[0]);
    failure = finishChild(child, deadline, failure);
    if (issue) *issue = failure;
    return failure ? nil : [data copy];
}
