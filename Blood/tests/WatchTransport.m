#import "WatchTransport.h"

#ifndef WATCH_TEST
#error Transport tests must use the local executable, not SSH.
#endif

#include <assert.h>
#include <signal.h>
#include <time.h>
#include <unistd.h>

// The test build replaces only the executable. Check the actual argument vector
// and environment in the child, not a separately constructed launch plan.
static int stub(int argc, char **argv) {
    if (argc < 4 || strcmp(argv[argc - 1], "python3 -I -B -") || strcmp(argv[argc - 3], "--")) return 1;
    NSMutableSet *options = [NSMutableSet set];
    for (int i = 1; i < argc - 3; i++) [options addObject:@(argv[i])];
    for (NSString *required in @[@"-T", @"-oBatchMode=yes", @"-oStrictHostKeyChecking=yes",
                                 @"-oUpdateHostKeys=no", @"-oCheckHostIP=no", @"-oVerifyHostKeyDNS=no",
                                 @"-oForwardAgent=no", @"-oForwardX11=no", @"-oClearAllForwardings=yes",
                                 @"-oTunnel=no", @"-oControlMaster=no", @"-oControlPath=none", @"-oControlPersist=no",
                                 @"-oPasswordAuthentication=no", @"-oKbdInteractiveAuthentication=no",
                                 @"-oPreferredAuthentications=publickey", @"-oPermitLocalCommand=no",
                                 @"-oProxyCommand=none", @"-oKnownHostsCommand=none", @"-oForkAfterAuthentication=no",
                                 @"-oStdinNull=no"]) {
        if (![options containsObject:required]) return 2;
    }
    const char *askpass = getenv("SSH_ASKPASS_REQUIRE");
    if (!askpass || strcmp(askpass, "never") || getenv("SSH_ASKPASS") || getenv("WATCH_TEST_API_KEY")) return 3;
    fputs("private stderr\n", stderr);
    NSString *mode = @(argv[argc - 2]);
    if ([mode isEqualToString:@"7.a_B-c"]) {
        NSData *input = [NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile];
        return fwrite(input.bytes, 1, input.length, stdout) == input.length ? 0 : 4;
    }
    if ([mode isEqualToString:@"exact"] || [mode isEqualToString:@"overflow"]) {
        char chunk[4096] = {0};
        for (int i = 0; i < 32; i++) fwrite(chunk, 1, sizeof chunk, stdout);
        if ([mode isEqualToString:@"overflow"]) fputc('!', stdout);
        return 0;
    }
    fputs("private partial stdout", stdout);
    fflush(stdout);
    if ([mode isEqualToString:@"stalled"] || [mode isEqualToString:@"closed"]) {
        signal(SIGTERM, SIG_IGN);
        if ([mode isEqualToString:@"closed"]) close(STDOUT_FILENO);
        sleep(20); // No stdin reads, with or without a still-open stdout.
    }
    return 5;
}

static void testAliases(void) {
    NSString *longest = [@"A" stringByPaddingToLength:63 withString:@"z" startingAtIndex:0];
    for (NSString *name in @[@"0", @"Z", @"7.a_B-c", longest]) assert(watchValidAlias(name));
    assert(!watchValidAlias(nil));
    for (NSString *name in @[@"", @"-oFoo", @".box", @"_box", @"a b", @"a\t", @"box\n",
                             @"a\0b", @"a:b", @"a/b", @"a@b", @"a;b", @"a$(id)", @"café",
                             @"９box", [longest stringByAppendingString:@"0"]]) {
        assert(!watchValidAlias(name));
    }
}

static void expectFailure(NSString *name, NSString *script, NSString *reason) {
    NSString *issue = nil;
    assert(!watchFetch(name, script, &issue));
    assert([issue isEqualToString:reason]);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc > 1) return stub(argc, argv);
        testAliases();
        setenv("WATCH_TEST_API_KEY", "test-only", 1);
        setenv("SSH_ASKPASS", "test-only", 1);
        NSString *script = @__FILE__;
        expectFailure(@"-bad", script, @"Invalid SSH alias.");
        expectFailure(@"valid", @".", @"Collector script unavailable.");
        expectFailure(@"failed", script, @"SSH command failed.");

        NSString *issue = @"stale";
        NSData *echo = watchFetch(@"7.a_B-c", script, &issue);
        assert(!issue && [echo isEqualToData:[NSData dataWithContentsOfFile:script]]);
        assert(watchFetch(@"exact", script, NULL).length == 131072);
        expectFailure(@"overflow", script, @"SSH output too large.");
        puts("WatchTransport: aliases, launch policy, stdin, stdout, errors and size limit passed");

        for (NSString *mode in @[@"stalled", @"closed"]) {
            uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
            expectFailure(mode, @(argv[0]), @"SSH request timed out.");
            double seconds = (clock_gettime_nsec_np(CLOCK_MONOTONIC) - start) / 1e9;
            assert(seconds > 0 && seconds <= 12);
            printf("WatchTransport: %s timeout passed (%.3fs)\n", mode.UTF8String, seconds);
        }
    }
    return 0;
}
