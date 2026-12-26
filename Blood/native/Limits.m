#import "Limits.h"
#include <poll.h>
#include <signal.h>
#include <unistd.h>

static NSDictionary *object(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
static BOOL decodeWindow(NSDictionary *window, id percentage, int64_t now, LimitSample *sample) {
    if (![percentage isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)percentage)==CFBooleanGetTypeID()) return NO;
    double value=[percentage doubleValue];
    if (!isfinite(value) || value<0 || value>100) return NO;
    int64_t reset=0;
    id date=window[@"resets_at"];
    if (date && date!=NSNull.null) {
        if (![date isKindOfClass:NSString.class] || [date length]>48) return NO;
        NSISO8601DateFormatter *format=[NSISO8601DateFormatter new];
        if ([date containsString:@"."]) format.formatOptions|=NSISO8601DateFormatWithFractionalSeconds;
        reset=[format dateFromString:date].timeIntervalSince1970;
        if (reset<=0) return NO;
    }
    *sample=(LimitSample){llround(value*100),now,reset};
    return YES;
}
static BOOL parseUsage(NSData *bytes,int64_t now,LimitSample out[2]) {
    NSString *stream=[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    for (NSString *line in [stream componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        NSDictionary *packet=object([NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]);
        NSDictionary *reply=object(packet[@"response"]);
        if (![packet[@"type"] isEqual:@"control_response"] || ![reply[@"request_id"] isEqual:@"hylium-usage"]) continue;
        NSDictionary *body=object(reply[@"response"]), *rate=object(body[@"rate_limits"]);
        if (![reply[@"subtype"] isEqual:@"success"] || body[@"rate_limits_available"]!=(__bridge id)kCFBooleanTrue || !rate) return NO;
        for (int i=0;i<2;i++) {
            NSDictionary *legacy=object(rate[i?@"seven_day":@"five_hour"]);
            decodeWindow(legacy,legacy[@"utilization"],now,&out[i]);
        }
        if ([rate[@"limits"] isKindOfClass:NSArray.class]) for (id entry in rate[@"limits"]) {
            NSDictionary *window=object(entry); id kind=window[@"kind"];
            int slot=[kind isEqual:@"weekly_all"]?1:([kind isEqual:@"session"] || [kind isEqual:@"five_hour"]?0:-1);
            if (slot<0) continue; // Never substitute model-specific limits.
            if (!decodeWindow(window,window[@"percent_precise"],now,&out[slot])) decodeWindow(window,window[@"percent"],now,&out[slot]);
        }
        return out[0].basis_points>=0 || out[1].basis_points>=0;
    }
    return NO;
}

BOOL read_claude_plan(NSString *home,int64_t now,LimitSample out[2]) {
    out[0]=out[1]=(LimitSample){-1,0,0};
    if (!home.isAbsolutePath || now<=0) return NO;
    NSTask *cli=[NSTask new];
    for (NSString *path in @[[home stringByAppendingPathComponent:@".local/bin/claude"],@"/opt/homebrew/bin/claude",@"/usr/local/bin/claude"]) {
        if ([NSFileManager.defaultManager isExecutableFileAtPath:path]) {cli.executableURL=[NSURL fileURLWithPath:path];break;}
    }
    if (!cli.executableURL) return NO;
    cli.currentDirectoryURL=[NSURL fileURLWithPath:@"/"];
    cli.environment=@{@"HOME":home,@"PATH":@"/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",@"TMPDIR":NSTemporaryDirectory(),
        @"DISABLE_TELEMETRY":@"1",@"DISABLE_AUTOUPDATER":@"1",@"CLAUDE_CODE_DISABLE_BACKGROUND_TASKS":@"1"};
    cli.arguments=@[@"-p",@"--input-format",@"stream-json",@"--output-format",@"stream-json",@"--verbose",@"--tools",@"",@"--setting-sources",@"",@"--strict-mcp-config",@"--mcp-config",@"{\"mcpServers\":{}}",@"--disable-slash-commands",@"--no-session-persistence",@"--safe-mode"];
    NSPipe *input=[NSPipe pipe],*output=[NSPipe pipe];
    cli.standardInput=input; cli.standardOutput=output; cli.standardError=NSFileHandle.fileHandleWithNullDevice;
    // One fixed control frame. Deliberately no user or assistant messages.
    NSData *request=[@"{\"type\":\"control_request\",\"request_id\":\"hylium-usage\",\"request\":{\"subtype\":\"get_usage\",\"skip_behaviors\":true}}\n" dataUsingEncoding:NSUTF8StringEncoding];
    if (![input.fileHandleForWriting writeData:request error:nil]) return NO;
    [input.fileHandleForWriting closeFile];
    dispatch_semaphore_t exited=dispatch_semaphore_create(0);
    cli.terminationHandler=^(NSTask *finished){(void)finished;dispatch_semaphore_signal(exited);};
    if (![cli launchAndReturnError:nil]) return NO;
    NSMutableData *received=[NSMutableData data];
    struct pollfd fd={output.fileHandleForReading.fileDescriptor,POLLIN,0};
    double end=NSProcessInfo.processInfo.systemUptime+10;
    BOOL eof=NO;
    while (received.length<=131072) {
        int ms=(end-NSProcessInfo.processInfo.systemUptime)*1000;
        if (ms<=0) break;
        int ready=poll(&fd,1,ms);
        if (ready<0 && errno==EINTR) continue;
        if (ready<=0 || !(fd.revents&(POLLIN|POLLHUP))) break;
        char chunk[4096]; ssize_t count=read(fd.fd,chunk,sizeof chunk);
        if (count<0 && errno==EINTR) continue;
        if (count<=0) {eof=count==0;break;}
        [received appendBytes:chunk length:count];
    }
    double left=MAX(0,end-NSProcessInfo.processInfo.systemUptime);
    if (!eof || dispatch_semaphore_wait(exited,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(left*NSEC_PER_SEC)))) {
        if (cli.running) kill(cli.processIdentifier,SIGKILL);
        return NO;
    }
    return cli.terminationStatus==0 && parseUsage(received,now,out);
}
