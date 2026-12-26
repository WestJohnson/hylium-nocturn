#import "Limits.h"
#include <assert.h>
#include <sys/stat.h>
static NSString *home;
static LimitSample result[2];
static BOOL test(NSString *json) {
    NSString *path=[home stringByAppendingPathComponent:@".local/bin/claude"];
    NSString *script=[NSString stringWithFormat:@"#!/bin/sh\nset -eu\n[ -z \"${API_SECRET:-}\" ]\nIFS= read -r frame\ncase $frame in *get_usage*skip_behaviors*) ;; *) exit 7;; esac\nif read extra; then exit 8; fi\nprintf '%%s\\n' '%@'\n",json];
    assert([script writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    assert(!chmod(path.fileSystemRepresentation,0700));
    return read_claude_plan(home,1700000000,result);
}
static NSString *reply(NSString *limits) {
    return [NSString stringWithFormat:@"{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"hylium-usage\",\"response\":{\"rate_limits_available\":true,\"rate_limits\":%@}}}",limits];
}
int main(void) { @autoreleasepool {
    home=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *fm=NSFileManager.defaultManager;
    assert([fm createDirectoryAtPath:[home stringByAppendingPathComponent:@".local/bin"] withIntermediateDirectories:YES attributes:nil error:nil]);
    setenv("API_SECRET","test",1);
    assert(test(reply(@"{\"limits\":[{\"kind\":\"weekly_all\",\"percent\":3,\"percent_precise\":3.14,\"resets_at\":\"2026-12-31T17:00:00+00:00\"},{\"kind\":\"weekly_scoped\",\"percent\":82}]}")));
    assert(result[0].basis_points==-1 && result[1].basis_points==314 && result[1].reset>1700000000);
    assert(test(reply(@"{\"five_hour\":{\"utilization\":0},\"seven_day\":{\"utilization\":100}}")));
    assert(result[0].basis_points==0 && result[1].basis_points==10000);
    assert(!test(reply(@"{\"five_hour\":{\"utilization\":true},\"seven_day\":{\"utilization\":101}}")));
    assert(!test(reply(@"{\"limits\":[false,{\"kind\":\"session\",\"percent\":1,\"resets_at\":\"invalid\"}]}")));
    assert(!test(@"{}") && !test(@"bad") && !test(reply(@"null")));
    assert(result[0].basis_points==-1 && result[1].basis_points==-1);
    assert([fm removeItemAtPath:home error:nil]);
    puts("Claude control-only request, percent precision, weekly isolation, true zero and invalid readings OK");
} }
