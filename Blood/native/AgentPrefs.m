#import "AgentPrefs.h"
#import "WatchTransport.h"
#include "Store.h"

#include <errno.h>
#include <unistd.h>

enum { inputLimit = 8192 };
static NSString *const themeKey = @"HyliumAppearance";
static NSString *const privacyKey = @"HyliumPrivacy";
static NSString *const serversKey = @"HyliumSSHHosts.v1";

static NSArray<NSString *> *themes(void) { return @[@"nocturne", @"aurora", @"nebula", @"moonlight"]; }

// Same admission rule as Fleet. A request must pass whole; stored entries that
// Fleet would skip on launch are skipped here too.
static NSArray *aliases(id value, BOOL strict) {
    if (![value isKindOfClass:NSArray.class]) return strict ? nil : @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (id alias in value) {
        BOOL valid = names.count < 8 && watchValidAlias(alias) && dashboard_label([alias UTF8String]);
        for (NSString *name in names) if (valid && [name caseInsensitiveCompare:alias] == NSOrderedSame) valid = NO;
        if (valid) [names addObject:alias];
        else if (strict) return nil;
    }
    return names;
}

static NSDictionary *current(NSUserDefaults *store) {
    NSInteger theme = MAX(0, MIN(3, [store integerForKey:themeKey]));
    return @{@"theme": themes()[(NSUInteger)theme], @"privacy": @([store boolForKey:privacyKey]),
             @"servers": aliases([store arrayForKey:serversKey], NO)};
}

static BOOL validSettings(id value) {
    if (![value isKindOfClass:NSDictionary.class] || [value count] != 3) return NO;
    id theme = value[@"theme"], privacy = value[@"privacy"];
    return [theme isKindOfClass:NSString.class] && [themes() containsObject:theme] &&
        (privacy == (id)kCFBooleanTrue || privacy == (id)kCFBooleanFalse) && aliases(value[@"servers"], YES);
}

static NSDictionary *readRequest(int input) {
    char bytes[inputLimit + 1];
    size_t used = 0;
    while (used < sizeof bytes) {
        ssize_t n = read(input, bytes + used, sizeof bytes - used);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return nil;
        if (n == 0) break;
        used += (size_t)n;
    }
    if (used > inputLimit) return nil;
    id request = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:used] options:0 error:NULL];
    if (![request isKindOfClass:NSDictionary.class]) return nil;
    if ([request count] == 0) return request;
    return [request count] == 2 && validSettings(request[@"expected"]) && validSettings(request[@"desired"]) ? request : nil;
}

static int fail(FILE *errors, int code, const char *message) {
    fprintf(errors, "%s\n", message);
    return code;
}

int nocturnPreferencesUsing(NSUserDefaults *store, int input, FILE *output, FILE *errors) {
    NSDictionary *request = readRequest(input);
    if (!request) return fail(errors, 2, "Invalid preferences request.");
    NSDictionary *settings = current(store), *desired = request[@"desired"];
    if (desired) {
        if (![settings isEqual:request[@"expected"]]) return fail(errors, 3, "Preferences changed. Read them again.");
        if (![settings[@"theme"] isEqual:desired[@"theme"]])
            [store setInteger:(NSInteger)[themes() indexOfObject:desired[@"theme"]] forKey:themeKey];
        if (![settings[@"privacy"] isEqual:desired[@"privacy"]])
            [store setBool:[desired[@"privacy"] boolValue] forKey:privacyKey];
        if (![settings[@"servers"] isEqual:desired[@"servers"]])
            [store setObject:desired[@"servers"] forKey:serversKey];
        BOOL saved = [store synchronize];
        settings = current(store);
        if (!saved || ![settings isEqual:desired]) return fail(errors, 1, "Preferences could not be saved.");
    }
    // Admitted aliases contain only letters, digits, dot, underscore and hyphen,
    // so they need no escaping. NSJSONSerialization would not keep field order.
    NSArray *servers = settings[@"servers"];
    NSString *list = servers.count ? [NSString stringWithFormat:@"\"%@\"", [servers componentsJoinedByString:@"\",\""]] : @"";
    NSString *json = [NSString stringWithFormat:@"{\"theme\":\"%@\",\"privacy\":%@,\"servers\":[%@]}",
                      settings[@"theme"], [settings[@"privacy"] boolValue] ? @"true" : @"false", list];
    if (fputs(json.UTF8String, output) == EOF || fflush(output)) return fail(errors, 1, "Preferences could not be returned.");
    return 0;
}

int nocturnPreferences(void) {
    @autoreleasepool {
        return nocturnPreferencesUsing(NSUserDefaults.standardUserDefaults, STDIN_FILENO, stdout, stderr);
    }
}
