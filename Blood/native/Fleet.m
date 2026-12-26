#import "Board.h"
#import "Fleet.h"
#import "WatchTransport.h"
#import "Discovery.h"
#import "Integrations.h"

static NSString *const key=@"HyliumSSHHosts.v1";
static NSString *ago(I stamp) {
    return stamp>0 ? [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:stamp] dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterMediumStyle]:@"Unavailable";
}
@implementation Fleet {
    __weak Board *owner;
    BOOL workingOnly;
    NSUInteger pending;
    NSMutableSet *requested;
    I previousTime;
}
- (instancetype)initWithBoard:(Board *)board {
    if ((self=[super init])) { owner=board; hosts=[NSMutableArray array]; }
    return self;
}
- (BOOL)allowed:(NSString *)alias {
    if (hosts.count>=8 || ![alias isKindOfClass:NSString.class] || !watchValidAlias(alias) || !dashboard_label(alias.UTF8String)) return NO;
    for (Remote *host in hosts) if ([host->alias caseInsensitiveCompare:alias]==NSOrderedSame) return NO;
    return YES;
}
- (void)restore {
    for (id alias in [NSUserDefaults.standardUserDefaults arrayForKey:key]) if ([self allowed:alias]) {
        Remote *host=[Remote new];host->alias=alias;[hosts addObject:host];
    }
}
- (void)save {
    NSMutableArray *names=[NSMutableArray array];for (Remote *host in hosts) [names addObject:host->alias];
    [NSUserDefaults.standardUserDefaults setObject:names forKey:key];
}
- (NSString *)name:(Remote *)host {
    Board *b=owner;
    if (host==local) return @"This Mac";
    if (b->s.masked) return [NSString stringWithFormat:@"Server %lu",[hosts indexOfObjectIdenticalTo:host]+1];
    return host->alias;
}
- (NSArray<Remote *> *)locations {
    return local ? [@[local] arrayByAddingObjectsFromArray:hosts] : hosts;
}
- (void)scanLocal:(BOOL)force {
    Board *b=owner;
    if (!b || b->qa || (b->s.paused && !force)) return;
    if (!local) local=[Remote new];
    I now=time(NULL);
    if (local->fetching || (!force && now>=local->attempted && now-local->attempted<10)) return;
    local->attempted=now; local->fetching=YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        Remote *result=[Remote new];
        BOOL valid=[result accept:discoverAgents(NSHomeDirectory(),now) now:time(NULL)];
        CFRunLoopPerformBlock(CFRunLoopGetMain(),kCFRunLoopCommonModes, ^{
            Board *board=self->owner;
            Remote *mac=self->local;
            mac->fetching=NO;
            if (!board || (board->s.paused && !force)) return;
            NSUInteger before=self->working, issues=self->offline, reports=self->reporting;
            if (valid) {
                mac->agents=result->agents; mac->captured=result->captured;
                mac->warnings=result->warnings; mac->issue=nil;
            } else mac->issue=@"Local discovery unavailable.";
            [self prepare];
            if (board->hubChanged) board->hubChanged();
            if (board->timer && (board->s.tab==4 || before!=self->working || issues!=self->offline || reports!=self->reporting)) board.needsDisplay=YES;
        });
        CFRunLoopWakeUp(CFRunLoopGetMain());
    }});
}
- (void)poll:(BOOL)force {
    Board *b=owner;
    if (!b || b->qa) return;
    if (force || b->timer) [self scanLocal:force];
    if (!hosts.count) return;
    BOOL automatic=b->timer && !b->s.paused;
    if (!force && !automatic && !requested.count) return;
    if (force) {
        requested=[NSMutableSet set];
        for (Remote *host in hosts) if (!host->fetching) [requested addObject:host];
    }
    I now=time(NULL);
    BOOL changed=NO;
    for (Remote *host in hosts) {
        if (pending>=2) break;
        I interval=60;
        if (host->failures) interval=MIN(900,interval*(1LL<<MIN(4,host->failures)));
        BOOL manual=[requested containsObject:host];
        if (host->fetching || (!manual && (!automatic || (now>=host->attempted && now-host->attempted<interval)))) continue;
        [requested removeObject:host];
        changed=YES;pending++; host->fetching=YES; host->attempted=now;
        NSString *alias=host->alias;
        NSString *script=[NSBundle.mainBundle pathForResource:@"collect" ofType:@"py"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{ @autoreleasepool {
            NSString *error=nil;
            NSData *data=script?watchFetch(alias,script,&error):nil;
            Remote *result=[Remote new];
            if (!script) error=@"Collector missing. Rebuild Hylium Nocturn.";
            if (![result accept:data now:time(NULL)]) error=error?:@"Invalid or delayed report. Check Python and the server clock.";
            dispatch_async(dispatch_get_main_queue(),^{
                self->pending--; host->fetching=NO;
                Board *board=self->owner;
                if (!board) return;
                if ([self->hosts containsObject:host] && (manual || !board->s.paused)) {
                    if (error || result->captured<host->captured) {
                        host->issue=error?:@"Out-of-order report. Check the server clock.";host->failures++;
                    } else {
                        host->agents=result->agents;host->captured=result->captured;host->warnings=result->warnings;
                        host->issue=nil;host->failures=0;
                    }
                    [self prepare]; board.needsDisplay=YES;
                }
                [self poll:NO];
            });
        }});
    }
    if (!changed) for (Remote *host in hosts) if ([host fresh:previousTime]!=[host fresh:now]) changed=YES;
    if (changed) { [self prepare]; b.needsDisplay=YES; }
}
- (void)prepare {
    Board *b=owner;
    if (!b) return;
    working=0;offline=0;reporting=0;
    NSArray *locations=[self locations];
    if (!locations.count) {display=nil;metrics=nil;return;}
    I now=time(NULL),ok=0,busy=0,limited=0; previousTime=now;
    NSMutableArray *rows=[NSMutableArray array];
    for (Remote *host in locations) {
        BOOL fresh=[host fresh:now];
        if (fresh && (!host->warnings || host->agents.count)) reporting++;
        if (fresh) ok++; else if (host->issue || host->captured) offline++;
        if (host->fetching) busy++;
        if (host->warnings) limited++;
        for (NSDictionary *a in host->agents) {
            I state=fresh?[a[@"state"] longLongValue]:4;
            if (state==1) working++;
            if (workingOnly && state!=1) continue;
            if (selection && selection!=host) continue;
            if (sourceFilter && ![sourceFilter isEqual:a[@"source"]]) continue;
            [rows addObject:@{@"agent":a,@"server":host,@"state":@(state)}];
        }
    }
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *x,NSDictionary *y){
        NSComparisonResult order=[x[@"state"] compare:y[@"state"]]; if (order!=NSOrderedSame) return order;
        return [(y[@"agent"][@"updated"]?:@0) compare:(x[@"agent"][@"updated"]?:@0)];
    }];
    display=rows;
    if (b->s.tab==4) b->s.scroll=MIN(b->s.scroll,MAX(0,(I)rows.count*62-b->s.height+310));
    I header[]={locations.count,(selection!=nil || sourceFilter!=nil || workingOnly),working,offline,busy,limited,ok,reporting};
    NSMutableData *packed=[NSMutableData dataWithBytes:header length:sizeof header];
    for (NSDictionary *row in display) {
        NSDictionary *a=row[@"agent"];
        I v[]={[row[@"state"] longLongValue],a[@"tokens"]?[a[@"tokens"] longLongValue]:-1,[a[@"updated"] longLongValue],[a[@"started"] longLongValue]};
        [packed appendBytes:v length:sizeof v];
    }
    metrics=packed;
}
- (NSString *)field:(I)i key:(I)k {
    Board *b=owner;
    if (k==80) return workingOnly?@"Working only":sourceFilter?agentSource(sourceFilter):selection?[self name:selection]:@"All locations";
    if (i<0 || i>=(I)display.count) return nil;
    NSDictionary *row=display[i], *a=row[@"agent"];
    if (k==82) {
        NSString *location=[self name:row[@"server"]], *source=agentSource(a[@"source"]);
        return b->s.masked || !a[@"name"] || [source isEqual:a[@"name"]] ? location : [NSString stringWithFormat:@"%@ · %@",source,location];
    }
    if (b->s.masked) return k==81?agentSource(a[@"source"]):@"Hidden";
    if (k==81) return a[@"name"]?:agentSource(a[@"source"]);
    if (k==83) return a[@"task"]?:a[@"project"]?:[a[@"source"] isEqual:@"openclaw"]?@"Session index":
        ([a[@"source"] isEqual:@"claude"] || [a[@"source"] isEqual:@"cursor"])?([a[@"state"] integerValue]==7?@"Recent session · state unknown":@"Lifecycle hook"):@"No public task label";
    return a[@"model"]?:@"Model unavailable";
}
- (void)changed {
    Board *b=owner;b->s.scroll=0;[self prepare];b.needsDisplay=YES;
}
- (void)choose:(NSMenuItem *)item {
    Board *b=owner; Remote *host=item.representedObject;
    if (item.tag==3) {selection=nil;workingOnly=NO;sourceFilter=item.representedObject;[self changed];return;}
    if (host && ![[self locations] containsObject:host]) return;
    if (item.tag==1 && host && host!=local) {
        NSAlert *a=[NSAlert new]; a.messageText=[NSString stringWithFormat:@"Stop watching %@?",[self name:host]];
        a.informativeText=@"Only this Mac’s saved shortcut and in-memory readings will be removed. No remote data will change.";
        [a addButtonWithTitle:@"Remove watcher"]; [a addButtonWithTitle:@"Cancel"];
        if ([a runModal]!=NSAlertFirstButtonReturn) return;
        [requested removeObject:host];[hosts removeObject:host]; [self save];selection=nil;sourceFilter=nil;workingOnly=NO;
    } else if (item.tag==2 && host) {
        NSString *message=host->issue?:host->fetching?@"Reading status…":host->warnings?@"A source is incomplete, absent, or the result was capped.":host==local?@"Local session metadata and opt-in heartbeats. No transcripts read.":@"Read-only SSH snapshot. Local usage and billing are separate.";
        [b details:[self name:host] body:[NSString stringWithFormat:@"%@\n\nLast check   %@\nLast report   %@\nAgents   %@\nWarnings   %lld\n\n%@",message,ago(host->attempted),ago(host->captured),host->captured && (host->agents.count || !host->warnings)?@(host->agents.count):@"—",host->warnings,host==local?@"Choose Integrations for live hooks and worker examples.":host->issue?@"Verify the SSH alias, key access, known host and Python 3.9+. Select Refresh to retry.":@"Only approved metadata is read. No command output or chat content."] anchor:b->anchor];return;
    } else {selection=host;sourceFilter=nil;workingOnly=NO;}
    [self changed];
}
- (void)menu:(BOOL)manage {
    Board *b=owner;NSMenu *menu=[NSMenu new];menu.autoenablesItems=NO;
    if (!manage) {
        NSMenuItem *all=[menu addItemWithTitle:@"All locations" action:@selector(choose:) keyEquivalent:@""];all.target=self;
        if (!selection && !workingOnly && !sourceFilter) all.state=NSControlStateValueOn;
    }
    for (Remote *host in [self locations]) {
        NSString *state=host->fetching?@"Checking…":host->issue?@"Unavailable":[host fresh:time(NULL)]?host->warnings?@"Partial":@"Connected":host->captured?@"Stale":@"Waiting";
        NSString *label=[NSString stringWithFormat:@"%@   ·   %@",[self name:host],state];
        if (manage) [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *item=[menu addItemWithTitle:label action:@selector(choose:) keyEquivalent:@""];
        item.target=self;item.representedObject=host;item.tag=manage?2:0;
        if (!manage && selection==host) item.state=NSControlStateValueOn;
        if (manage && host!=local) {
            NSMenuItem *remove=[menu addItemWithTitle:@"Remove watcher…" action:@selector(choose:) keyEquivalent:@""];
            remove.target=self;remove.representedObject=host;remove.tag=1;
        }
    }
    if (!manage) {
        NSMutableSet *seen=[NSMutableSet set];
        for (Remote *h in [self locations]) for (NSDictionary *a in h->agents) [seen addObject:a[@"source"]];
        if (seen.count) [menu addItem:NSMenuItem.separatorItem];
        for (NSString *src in [seen.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
            NSMenuItem *item=[menu addItemWithTitle:agentSource(src) action:@selector(choose:) keyEquivalent:@""];
            item.target=self;item.tag=3;item.representedObject=src;
            if ([sourceFilter isEqual:src]) item.state=NSControlStateValueOn;
        }
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(manage?NSWidth(b.bounds)-190:234,220) inView:b];
}
- (void)add {
    Board *b=owner;
    if (b->qa) return;
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--local-only"]) {
        [b details:@"Local-only session" body:@"Launch Hylium Nocturn normally to add or restore server watchers." anchor:b->anchor];return;
    }
    if (b->s.masked || b->s.paused || hosts.count>=8) {
        [b details:@"Add server" body:b->s.masked?@"Turn off privacy mode before entering a server alias.":b->s.paused?@"Resume monitoring before connecting a server.":@"Eight servers are already configured. Remove a watcher to add another." anchor:b->anchor];return;
    }
    NSAlert *sheet=[NSAlert new];sheet.messageText=@"Watch a server";
    sheet.informativeText=@"Enter an existing, trusted SSH alias. Hylium Nocturn will run its bundled read-only Python collector over SSH now, then every minute while visible. No install. Only the alias is saved on this Mac. Never enter a password or key.";
    NSTextField *field=[[NSTextField alloc] initWithFrame:NSMakeRect(0,0,325,27)];field.placeholderString=@"SSH alias, e.g. studio-vps";
    sheet.accessoryView=field;sheet.window.initialFirstResponder=field;
    [sheet addButtonWithTitle:@"Connect & watch"];[sheet addButtonWithTitle:@"Cancel"];
    if ([sheet runModal]!=NSAlertFirstButtonReturn) return;
    NSString *alias=[field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![self allowed:alias]) {
        [b details:@"Check your SSH alias" body:@"Use a unique short alias with letters, numbers, dots, underscores or hyphens. Start with a letter or number. No user@host, shell options or URLs." anchor:b->anchor];return;
    }
    Remote *host=[Remote new];host->alias=alias;[hosts addObject:host];[self save];
    selection=host;sourceFilter=nil;workingOnly=NO;[self changed];[self poll:NO];
}
- (void)handle:(I)event value:(I)value anchor:(NSRect)rect {
    Board *b=owner;
    if (event==77) { if (b->qa) b->qaInsight=@"Integrations"; else showIntegrations(b); return; }
    if (event==71) { if (!b->qa) [self add]; return; }
    if (event==72 || event==73) {if (!b->qa) [self menu:event==73 || value==2];return;}
    if (event==75) {
        [b details:@"Connect with SSH" body:@"1   Use a trusted alias in ~/.ssh/config with key-based access. Verify its host key independently before connecting.\n\n2   The server needs Python 3.9+ and permission to read the agent user’s metadata. No ports to open.\n\n3   Choose Add server. Hylium Nocturn checks the remote home for supported sessions and heartbeats. Choose Integrations for setup.\n\nChecks stop when paused or hidden. No private keys or remote logs are stored here." anchor:rect];return;
    }
    if (event==76) {selection=nil;sourceFilter=nil;workingOnly=!workingOnly;[self changed];return;}
    if (event!=74 || value<0 || value>=(I)display.count) return;
    NSDictionary *row=display[value], *a=row[@"agent"];Remote *h=row[@"server"];
    NSArray *states=@[@"",@"Working",@"Blocked",@"Error",@"Stale",@"Idle",@"Finished",@"Unknown"];
    NSString *note=@"Reported counters stay separate from local billing.";
    if ([a[@"source"] isEqual:@"openclaw"]) note=@"OpenClaw context size, not cumulative usage. Excluded from billing totals.";
    if ([a[@"source"] isEqual:@"claude"] || [a[@"source"] isEqual:@"cursor"]) note=[a[@"state"] integerValue]==7?@"File activity does not prove work. Add a lifecycle hook in Integrations for live status.":@"Lifecycle event from the agent hook. No transcript content is collected.";
    if (![h fresh:time(NULL)]) note=@"Last known snapshot only. A fresh check is required.";
    NSString *body=[NSString stringWithFormat:@"%@   ·   %@   ·   %@\n\nTask   %@\nProject   %@\nModel   %@\nTokens   %@\n\nStarted   %@\nActivity   %@\nLast check   %@\n\n%@",[self name:h],agentSource(a[@"source"]),states[[row[@"state"] unsignedIntegerValue]],b->s.masked?@"Hidden":a[@"task"]?:@"Not shared",b->s.masked?@"Hidden":a[@"project"]?:@"—",[self field:value key:84],a[@"tokens"]?:@"Unavailable",ago([a[@"started"] longLongValue]),ago([a[@"updated"] longLongValue]),ago(h->captured),note];
    [b details:[self field:value key:81] body:body anchor:rect];
}
@end