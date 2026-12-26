#import "AgentPrefs.h"

#undef NDEBUG
#include <assert.h>
#include <unistd.h>

static NSString *const empty = @"{\"theme\":\"nocturne\",\"privacy\":false,\"servers\":[]}";
static NSString *const invalidText = @"Invalid preferences request.\n";
static NSString *const staleText = @"Preferences changed. Read them again.\n";

@interface FailingStore : NSUserDefaults
@end
@implementation FailingStore
- (BOOL)synchronize { return NO; }
@end
@interface IgnoringStore : NSUserDefaults
@end
@implementation IgnoringStore
- (void)setBool:(BOOL)value forKey:(NSString *)key { (void)value; (void)key; }
@end

static NSString *contents(FILE *file) {
    NSMutableData *data = [NSMutableData data];
    char bytes[4096];
    size_t n;
    rewind(file);
    while ((n = fread(bytes, 1, sizeof bytes, file))) [data appendBytes:bytes length:n];
    fclose(file);
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}
static FILE *inputFile(NSString *request) {
    FILE *file = tmpfile();
    assert(file);
    NSData *data = [request dataUsingEncoding:NSUTF8StringEncoding];
    assert(fwrite(data.bytes, 1, data.length, file) == data.length && !fflush(file));
    assert(lseek(fileno(file), 0, SEEK_SET) == 0);
    return file;
}
// Every failure must have empty stdout and exactly one fixed message.
static void expect(NSUserDefaults *store, NSString *request, int code, NSString *text) {
    FILE *input = inputFile(request), *output = tmpfile(), *errors = tmpfile();
    assert(output && errors);
    int result = nocturnPreferencesUsing(store, fileno(input), output, errors);
    fclose(input);
    NSString *out = contents(output), *err = contents(errors);
    if (result != code || ![out isEqualToString:code ? @"" : text] || ![err isEqualToString:code ? text : @""]) {
        fprintf(stderr, "request %s\ngot %d out=%s err=%s", request.UTF8String, result, out.UTF8String, err.UTF8String);
        abort();
    }
}
static NSString *settings(NSString *theme, NSString *privacy, NSString *servers) {
    return [NSString stringWithFormat:@"{\"theme\":%@,\"privacy\":%@,\"servers\":%@}", theme, privacy, servers];
}
static NSString *change(NSString *expected, NSString *desired) {
    return [NSString stringWithFormat:@"{\"expected\":%@,\"desired\":%@}", expected, desired];
}

int main(void) {
    @autoreleasepool {
        // A path suite keeps the synthetic plist out of ~/Library/Preferences.
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *suite = [folder stringByAppendingPathComponent:@"prefs"];
        NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
        assert(store && ![store objectForKey:@"HyliumSSHHosts.v1"]);
        [store setObject:@"synthetic-private" forKey:@"Unrelated"];

        expect(store, @"{}", 0, empty);
        expect(store, [@"{}" stringByPaddingToLength:8192 withString:@" " startingAtIndex:0], 0, empty);
        expect(store, [@"{}" stringByPaddingToLength:8193 withString:@" " startingAtIndex:0], 2, invalidText);

        NSString *full = settings(@"\"aurora\"", @"true", @"[\"Lab\",\"b.c_d-1\"]");
        expect(store, change(empty, empty), 0, empty);
        assert(![store objectForKey:@"HyliumAppearance"] && ![store objectForKey:@"HyliumPrivacy"] && ![store objectForKey:@"HyliumSSHHosts.v1"]);
        expect(store, change(empty, full), 0, full);
        assert([store integerForKey:@"HyliumAppearance"] == 1);
        expect([[NSUserDefaults alloc] initWithSuiteName:suite], @"{}", 0, full);
        expect(store, change(empty, full), 3, staleText);
        expect(store, change(settings(@"\"aurora\"", @"true", @"[\"b.c_d-1\",\"Lab\"]"), empty), 3, staleText);

        NSMutableArray<NSString *> *bad = [@[@"", @"{", @"[]", @"null", @"7", @"{\"other\":1}", @"{}{}",
            [NSString stringWithFormat:@"{\"expected\":%@}", full], [NSString stringWithFormat:@"{\"desired\":%@}", full],
            [NSString stringWithFormat:@"{\"expected\":%@,\"desired\":%@,\"key\":1}", full, full],
            change(full, @"{}"), change(full, @"null"), change(@"[]", full),
            change(full, @"{\"theme\":\"aurora\",\"privacy\":true}"),
            change(full, @"{\"theme\":\"aurora\",\"privacy\":true,\"servers\":[],\"Unrelated\":\"x\"}"),
            change(full, @"{\"theme\":\"aurora\",\"privacy\":true,\"Unrelated\":[]}")] mutableCopy];
        for (NSString *theme in @[@"\"Aurora\"", @"\"\"", @"1", @"null", @"[]"]) [bad addObject:change(full, settings(theme, @"true", @"[]"))];
        for (NSString *privacy in @[@"0", @"1", @"\"true\"", @"null"]) [bad addObject:change(full, settings(@"\"aurora\"", privacy, @"[]"))];
        for (NSString *servers in @[@"null", @"{}", @"\"lab\"", @"[1]", @"[null]", @"[\"\"]", @"[\"-oProxy\"]", @"[\"user@host\"]",
                                    @"[\"a b\"]", @"[\"a\\u0000b\"]", @"[\"caf\\u00e9\"]", @"[\"a\\n\"]", @"[\"lab\",\"LAB\"]",
                                    @"[\"sk-synthetic\"]", @"[\"abcdefghijklmnopqrstuvwxyz0123456789\"]",
                                    @"[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\",\"7\",\"8\",\"9\"]"]) {
            [bad addObject:change(full, settings(@"\"aurora\"", @"true", servers))];
            [bad addObject:change(settings(@"\"aurora\"", @"true", servers), full)];
        }
        for (NSString *request in bad) expect(store, request, 2, invalidText);
        expect(store, @"{}", 0, full);

        NSString *prior = full;
        for (NSString *theme in @[@"\"nocturne\"", @"\"aurora\"", @"\"nebula\"", @"\"moonlight\""]) {
            NSString *next = settings(theme, @"false", @"[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\",\"7\",\"8\"]");
            expect(store, change(prior, next), 0, next);
            prior = next;
        }
        assert([store integerForKey:@"HyliumAppearance"] == 3);

        // Values the app clamps or skips on launch stay untouched until changed.
        NSArray *raw = @[@"lab", @"LAB", @"bad alias", @7];
        [store setInteger:9 forKey:@"HyliumAppearance"];
        [store setObject:raw forKey:@"HyliumSSHHosts.v1"];
        NSString *shown = settings(@"\"moonlight\"", @"false", @"[\"lab\"]"), *masked = settings(@"\"moonlight\"", @"true", @"[\"lab\"]");
        expect(store, change(shown, masked), 0, masked);
        assert([store integerForKey:@"HyliumAppearance"] == 9 && [[store arrayForKey:@"HyliumSSHHosts.v1"] isEqual:raw]);
        expect([[FailingStore alloc] initWithSuiteName:suite], change(masked, masked), 1, @"Preferences could not be saved.\n");
        expect([[IgnoringStore alloc] initWithSuiteName:suite], change(masked, shown), 1, @"Preferences could not be saved.\n");
        expect(store, change(masked, empty), 0, empty);
        assert([[store stringForKey:@"Unrelated"] isEqualToString:@"synthetic-private"]);

        // Read only: this unbundled binary's standard domain is not Hylium's.
        assert(!NSBundle.mainBundle.bundleIdentifier);
        FILE *input = inputFile(@"{}"), *output = tmpfile();
        int savedIn = dup(STDIN_FILENO), savedOut = dup(STDOUT_FILENO);
        assert(output && savedOut >= 0 && dup2(fileno(input), STDIN_FILENO) >= 0 && dup2(fileno(output), STDOUT_FILENO) >= 0);
        int result = nocturnPreferences();
        dup2(savedOut, STDOUT_FILENO); close(savedOut);
        if (savedIn >= 0) { dup2(savedIn, STDIN_FILENO); close(savedIn); }
        fclose(input);
        assert(result == 0 && [contents(output) isEqualToString:empty]);

        [store removePersistentDomainForName:suite];
        [store synchronize];
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
        printf("AgentPrefs: read, write, stale, storage failure and %lu invalid requests passed\n", (unsigned long)bad.count);
    }
    return 0;
}
