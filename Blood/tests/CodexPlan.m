#import "CodexPlan.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

// This binary is also the stub: the test links it as <home>/.local/bin/codex.
// Nothing here starts the real CLI or touches an account.
static const int64_t now = 1798254498;
static NSString *home;
static LimitSample out[2];

static NSString *path(NSString *name) { return [home stringByAppendingPathComponent:name]; }

static void put(NSString *name, NSString *text) {
    assert([text writeToFile:path(name) atomically:YES encoding:NSUTF8StringEncoding error:nil]);
}

static NSString *get(NSString *name) {
    return [NSString stringWithContentsOfFile:path(name) encoding:NSUTF8StringEncoding error:nil];
}

static NSDictionary *next_line(void) {
    char line[4096];
    if (!fgets(line, sizeof line, stdin)) return nil;
    return [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:strlen(line)] options:0 error:nil];
}

static void say(NSString *text) { fputs(text.UTF8String, stdout); fflush(stdout); }

extern char **environ;

// Writes "ok" only after the whole conversation was exactly what the protocol allows.
static int stub(int argc, char **argv) {
    home = @(getenv("HOME"));
    NSString *mode = get(@"mode");
    assert(argc == 4 && !strcmp(argv[2], "--listen") && !strcmp(argv[3], "stdio://"));
    for (char **item = environ; *item; item++)
        assert(!strncmp(*item, "HOME=", 5) || !strncmp(*item, "PATH=", 5) || !strncmp(*item, "TMPDIR=", 7)
            || !strcmp(*item, "ZDOTDIR=/var/empty") || !strncmp(*item, "__CF", 4));
    assert(getsid(0) == getpid());
    if ([mode isEqual:@"exit"]) return 3;

    NSDictionary *hello = next_line();
    assert([hello[@"method"] isEqual:@"initialize"] && [hello[@"id"] isEqual:@1]);
    assert([hello[@"params"][@"clientInfo"][@"name"] length] && [hello[@"params"][@"clientInfo"][@"version"] length]);
    if ([mode isEqual:@"deaf"]) close(STDIN_FILENO);
    if ([mode isEqual:@"flood"]) for (;;) say(@"{\"method\":\"noise\",\"params\":{}}\n");
    if ([mode isEqual:@"oneline"]) for (;;) say(@"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx");
    say(@"{\"method\":\"early\"}\n{\"id\":1,\"result\":{\"userAgent\":\"stub\"}}\n");
    if ([mode isEqual:@"deaf"]) for (;;) pause();

    assert([next_line() isEqual:@{@"method": @"initialized"}]);
    assert(([next_line() isEqual:@{@"id": @2, @"method": @"account/rateLimits/read"}]));
    if ([mode isEqual:@"hang"]) {
        // A helper in our group and a steady trickle: neither may outlive or extend the deadline.
        pid_t helper = fork();
        if (!helper) for (;;) pause();
        put(@"pids", [NSString stringWithFormat:@"%d %d", getpid(), helper]);
        for (;;) { say(@"{\"method\":\"tick\"}\n"); usleep(50000); }
    }
    // Another id, a server request reusing ours, and a boolean id must all be passed over.
    say(@"{\"id\":7,\"result\":{}}\n{\"id\":2,\"method\":\"ask\",\"params\":{}}\n{\"id\":true,\"result\":{}}\n");
    NSString *reply = get(@"reply");
    say([reply substringToIndex:reply.length / 2]);
    usleep(2000);
    say([reply substringFromIndex:reply.length / 2]);
    if ([mode isEqual:@"stay"]) {
        put(@"pids", [NSString stringWithFormat:@"%d %d", getpid(), getpid()]);
        for (;;) pause();
    }
    if (!next_line() && feof(stdin)) put(@"ok", @"");
    return 0;
}

static double load(void) {
    memset(out, 0x55, sizeof out);
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    BOOL found = read_codex_plan(home, now, out);
    double seconds = (double)(clock_gettime_nsec_np(CLOCK_MONOTONIC) - start) / NSEC_PER_SEC;
    assert(found == (out[0].basis_points >= 0 || out[1].basis_points >= 0));
    return seconds;
}

static BOOL is(int i, int64_t used, int64_t reset) {
    return out[i].basis_points == used && out[i].captured == (used < 0 ? 0 : now) && out[i].reset == reset;
}

static BOOL unknown(void) { return is(0, -1, 0) && is(1, -1, 0); }

static void reply(NSString *text) {
    put(@"reply", [text stringByAppendingString:@"\n"]);
    [NSFileManager.defaultManager removeItemAtPath:path(@"ok") error:nil];
    load();
    assert(get(@"ok"));
}

static void result(NSString *text) { reply([NSString stringWithFormat:@"{\"id\":2,\"result\":{%@}}", text]); }

static NSString *window(NSString *used, NSString *minutes, NSString *reset) {
    return [NSString stringWithFormat:@"{\"usedPercent\":%@,\"windowDurationMins\":%@,\"resetsAt\":%@}", used, minutes, reset];
}

// One bad 5h window must be refused without losing the good weekly one.
static void skip(NSString *bad) {
    result([NSString stringWithFormat:@"\"rateLimits\":{\"primary\":%@,\"secondary\":%@}", bad, window(@"9", @"10080", @"1798300000")]);
    assert(is(0, -1, 0) && is(1, 900, 1798300000));
}

static int open_files(void) {
    int count = 0;
    for (int fd = 0; fd < 1024; fd++) count += fcntl(fd, F_GETFD) >= 0;
    return count;
}

static void gone(void) {
    for (NSString *pid in [get(@"pids") componentsSeparatedByString:@" "]) {
        int tries = 200;
        while (kill(pid.intValue, 0) == 0 && tries--) usleep(10000);
        assert(kill(pid.intValue, 0) < 0 && errno == ESRCH);
    }
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc > 1 && !strcmp(argv[1], "app-server")) return stub(argc, argv);

    NSFileManager *fm = NSFileManager.defaultManager;
    home = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert([fm createDirectoryAtPath:path(@".local/bin") withIntermediateDirectories:YES attributes:nil error:nil]);
    // Must not reach the stub, whose environment check would fail.
    setenv("OPENAI_API_KEY", "synthetic", 1);
    setenv("CODEX_API_KEY", "synthetic", 1);
    setenv("CODEX_HOME", "/nonexistent", 1);

    NSString *none = nil;
    for (NSString *bad in @[@"", @"relative"]) { assert(!read_codex_plan(bad, now, out)); assert(unknown()); }
    assert(!read_codex_plan(none, now, out)); assert(unknown());
    // With no CLI in home, a real one elsewhere would run, so only check on a machine without it.
    if (![fm fileExistsAtPath:@"/opt/homebrew/bin/codex"] && ![fm fileExistsAtPath:@"/usr/local/bin/codex"]) {
        load();
        assert(unknown());
    }

    assert([fm createSymbolicLinkAtPath:path(@".local/bin/codex") withDestinationPath:NSBundle.mainBundle.executablePath error:nil]);
    put(@"mode", @"normal");
    int files = open_files();

    // Both slot orders, a valid zero, full use, and an absent or null reset.
    NSString *five = window(@"0", @"300", @"1798260000"), *week = window(@"100", @"10080", @"null");
    result([NSString stringWithFormat:@"\"rateLimits\":{\"limitId\":\"codex\",\"primary\":%@,\"secondary\":%@}", five, week]);
    assert(is(0, 0, 1798260000) && is(1, 10000, 0));
    result([NSString stringWithFormat:@"\"rateLimitsByLimitId\":null,\"rateLimits\":{\"primary\":%@,\"secondary\":%@}", week, five]);
    assert(is(0, 0, 1798260000) && is(1, 10000, 0));
    result(@"\"rateLimits\":{\"primary\":{\"usedPercent\":42,\"windowDurationMins\":10080},\"secondary\":null}");
    assert(is(0, -1, 0) && is(1, 4200, 0));

    // The Codex pool wins over the single view; other pools never stand in for it.
    NSString *other = window(@"77", @"300", @"null");
    result([NSString stringWithFormat:@"\"rateLimits\":{\"primary\":%@},\"rateLimitsByLimitId\":{\"codex_other\":{\"limitId\":\"codex_other\",\"primary\":%@},\"codex\":{\"limitId\":\"codex\",\"primary\":%@}}", other, other, five]);
    assert(is(0, 0, 1798260000) && is(1, -1, 0));
    result([NSString stringWithFormat:@"\"rateLimits\":{\"primary\":%@},\"rateLimitsByLimitId\":{\"codex_other\":{\"primary\":%@}}", other, other]);
    assert(unknown());
    result([NSString stringWithFormat:@"\"rateLimits\":{\"limitId\":\"codex_other\",\"primary\":%@}", other]);
    assert(unknown());
    result([NSString stringWithFormat:@"\"rateLimits\":{\"primary\":%@},\"rateLimitsByLimitId\":true", other]);
    assert(unknown());

    for (NSString *used in @[@"true", @"false", @"null", @"\"5\"", @"-1", @"101", @"[]"]) skip(window(used, @"300", @"null"));
    for (NSString *minutes in @[@"true", @"null", @"\"300\"", @"299", @"300.5", @"0"]) skip(window(@"5", minutes, @"null"));
    for (NSString *reset in @[@"true", @"false", @"\"1798260000\"", @"0", @"-5", @"1.5", @"1798260000000", @"1e300", @"{}"])
        skip(window(@"5", @"300", reset));
    for (NSString *bad in @[@"null", @"true", @"[]", @"\"x\"", @"{}"]) skip(bad);

    // Replies that are errors, the wrong shape, or not JSON.
    for (NSString *text in @[@"{\"id\":2,\"error\":{\"code\":-32600,\"message\":\"synthetic\"}}", @"{\"id\":2}",
                             @"{\"id\":2,\"result\":null}", @"{\"id\":2,\"result\":[]}", @"{\"id\":2,\"result\":{}}",
                             @"{\"id\":2,\"result\":{\"rateLimits\":true}}", @"[]", @"not json"]) {
        reply(text);
        assert(unknown());
    }

    // An early exit, a closed stdin and endless output all fail at once.
    for (NSString *mode in @[@"exit", @"deaf", @"flood", @"oneline"]) {
        put(@"mode", mode);
        assert(load() < 5);
        assert(unknown());
    }

    // An answer still counts when Codex ignores EOF, and Codex is then killed.
    put(@"mode", @"stay");
    put(@"reply", [NSString stringWithFormat:@"{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":%@}}}\n", five]);
    assert(load() < 5);
    assert(is(0, 0, 1798260000));
    gone();

    put(@"mode", @"hang");
    double seconds = load();
    assert(seconds > 8 && seconds < 10);
    assert(unknown());
    gone();

    // No descriptor and no child, running or zombie, is left behind.
    assert(open_files() == files);
    int tries = 200;
    while (waitpid(-1, NULL, WNOHANG) >= 0 && tries--) usleep(10000);
    assert(waitpid(-1, NULL, WNOHANG) < 0 && errno == ECHILD);
    assert([fm removeItemAtPath:home error:nil]);
    printf("CodexPlan: ok, timeout after %.2fs\n", seconds);
} }
