#import "Board.h"
#import "Providers.h"
#import "Fleet.h"
#import "Insights.h"
#import "Settings.h"
#import "Integrations.h"
#import "Backdrop.h"
#import "Usage.h"
#import "Glance.h"

#define REQUIRE(x) do { if (!(x)) {fprintf(stderr,"QA failed at line %d\n",__LINE__);return 2;} } while (0)
// Use the actual frontmost hit map, not action IDs alone. A detail link must
// work at its on-screen coordinates without taking focus or exposing a window.
static NSUInteger detailClicks;
static BOOL checkLinks(Board *b) {
    NSData *map=[b->hits copy];const Target *targets=map.bytes;
    NSUInteger count=map.length/sizeof(Target);
    for (NSUInteger i=0;i<count;i++) {
        Target t=targets[i]; if (t.event<40 || t.event>=70) continue;
        NSPoint p=NSMakePoint(NSMidX(t.rect),NSMidY(t.rect));
        BOOL covered=NO;
        for (NSUInteger j=i+1;j<count;j++) if (NSPointInRect(p,targets[j].rect)) {covered=YES;break;}
        if (covered) continue;
        b->qaInsight=nil;
        if (![b click:p] || b->qaInsight.length<10 || [b->qaInsight containsString:@"(null)"]) {
            fprintf(stderr,"Detail failed: event %lld on tab %lld\n",t.event,b->s.tab);return NO;
        }
        detailClicks++;
    }
    return YES;
}
static BOOL save(Board *b,NSString *dir,NSString *name) {
    @autoreleasepool {
        if (!b->qa || !b->s.masked || b->search.stringValue.length) return NO;
        [b layoutSubtreeIfNeeded]; [b displayIfNeeded];
        NSBitmapImageRep *rep=[b bitmapImageRepForCachingDisplayInRect:b.bounds];
        [b cacheDisplayInRect:b.bounds toBitmapImageRep:rep];
        NSData *image=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *file=[NSString stringWithFormat:@"%@-%d.png",name,(int)b.bounds.size.width];
        return image.length>10000 && checkLinks(b) && [image writeToFile:[dir stringByAppendingPathComponent:file] atomically:YES];
    }
}
static BOOL captureCard(NSView *view,NSString *dir,NSString *name) {
    [view layoutSubtreeIfNeeded]; [view displayIfNeeded];
    NSBitmapImageRep *rep=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    NSData *image=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return image.length>2000 && [image writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES];
}
BOOL verifyCard(GlanceView *card,Board *board,NSString *dir) {
    NSRect frame=card.bounds;frame.origin=NSMakePoint(-20000,-20000);
    NSWindow *win=[[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed=NO;win.alphaValue=0;win.contentView=card;[win orderBack:nil];
    if (!captureCard(card,dir,@"MenuUsage.png")) return NO;
    I now=time(NULL);
    [card updateAccount:nil key:nil hermes:-1 now:now paused:NO];
    if (!captureCard(card,dir,@"Fixture-Loading.png")) return NO;
    NSArray<NSAccessibilityElement *> *buttons=card.accessibilityChildren;
    if (buttons.count!=5 || ![buttons[0].accessibilityLabel containsString:@"Loading"]) return NO;
    [card updateAccount:nil key:nil hermes:-1 now:now paused:YES];
    if ([buttons[0].accessibilityLabel containsString:@"Loading"]) return NO;
    KeyUsage absent={0,-1,-1,-1,-1,-1,-1,0,0,0,now,0};
    [card updateAccount:NSData.data key:[NSData dataWithBytes:&absent length:sizeof absent] hermes:-1 now:now paused:NO];
    if (![buttons[4].accessibilityLabel containsString:@"Set up tracking"]) return NO;
    if (!captureCard(card,dir,@"Fixture-Missing.png")) return NO;
    I extra[AccountLength]={-1,0,0,110,now,now+3600,-1,0,0,-1,0,0};
    extra[32]=Reported;extra[33]=Failed;extra[30]=now;extra[31]=1;
    [card updateAccount:[NSData dataWithBytes:extra length:sizeof extra] key:nil hermes:-1 now:now paused:NO];
    if (![buttons[0].accessibilityLabel containsString:@"Partial scan"] ||
        ![buttons[1].accessibilityLabel containsString:@"Not reported"] ||
        ![buttons[1].accessibilityLabel containsString:@"1.1% used"] ||
        ![buttons[2].accessibilityLabel containsString:@"Not connected"]) return NO;
    if (!captureCard(card,dir,@"Fixture-Partial.png")) return NO;
    // Synthetic boundary cases; not a provider reading or user preview.
    I values[31]={0,now-22,now+7320,10000,now-42,now+86400,9525,now-3,now+124,4000,now-200,now+460000};
    values[30]=now;
    KeyUsage key={now-150,4000000,0,50000,3000000,5000000,1000000,3,0,0,now,0};
    NSData *a=[NSData dataWithBytes:values length:sizeof values], *k=[NSData dataWithBytes:&key length:sizeof key];
    [card updateAccount:a key:k hermes:0 now:now paused:NO];
    if (!captureCard(card,dir,@"Fixture-Thresholds.png")) return NO;
    if (![buttons[0].accessibilityLabel containsString:@"0 tokens"] || ![buttons[1].accessibilityLabel containsString:@"100% used"]) return NO;
    const NSInteger tags[]={3,3,3,7,6}, ys[]={40,124,165,215,254};
    if ([card tagAtPoint:NSMakePoint(2,1)]!=-1) return NO;
    for (int i=0;i<5;i++) {
        NSInteger tag=tags[i];NSPoint p=NSMakePoint(130,ys[i]);
        if ([card tagAtPoint:p]!=tag) return NO;
        [board act:1 value:0];
        for (int j=0;j<2;j++) {
            NSEvent *event=[NSEvent mouseEventWithType:j?NSEventTypeLeftMouseUp:NSEventTypeLeftMouseDown
                location:[card convertPoint:p toView:nil] modifierFlags:0 timestamp:0 windowNumber:win.windowNumber
                context:nil eventNumber:0 clickCount:1 pressure:1];
            if (j) [card mouseUp:event]; else [card mouseDown:event];
        }
        if (board->s.tab!=3 || board->s.billing!=(tag==3?1:tag==6?2:0)) return NO;
        [board act:1 value:0];
        if (![buttons[i] accessibilityPerformPress] || board->s.tab!=3 || board->s.billing!=(tag==3?1:tag==6?2:0)) return NO;
    }
    puts("Five usage rows: mouse down/up and accessibility press routes OK");
    [card updateAccount:a key:k hermes:0 now:now+3850 paused:NO];
    if (![buttons[0].accessibilityLabel containsString:@"Stale"] || ![buttons[4].accessibilityLabel containsString:@"Stale"]) return NO;
    if (!captureCard(card,dir,@"Fixture-Stale.png")) return NO;
    [card updateAccount:a key:k hermes:0 now:now paused:YES];
    if (!captureCard(card,dir,@"Fixture-Paused.png")) return NO;
    [win orderOut:nil]; [win close];
    return YES;
}
static void key(Board *b,unsigned short code) {
    NSEvent *e=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:b.window.windowNumber context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code];
    [b keyDown:e];
}
static NSData *verifiedAccount;
NSData *qaUsage(void) {return verifiedAccount ?: readAccount(NSHomeDirectory(),time(NULL));}
int renderQA(NSString *dir) {
    REQUIRE([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    [NSApp finishLaunching];
    Reader *r=[Reader new]; time_t now=time(NULL);
    Snapshot *d=[r load:NSHomeDirectory() at:now force:YES];
    REQUIRE(d->items.count && d->hermes>=0 && d->codex>=0);
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--render-live"]) {
        Board *probe=[[Board alloc] initWithFrame:NSMakeRect(0,0,1020,650)];
        probe->onlinePlans=YES;probe->s.masked=1;[probe install:d at:now];
        __block BOOL done=NO;
        __weak Board *weak=probe;
        probe->usageChanged=^{
            Board *owner=weak;
            if (!owner || owner->account.length!=AccountLength*sizeof(I)) return;
            const I *a=owner->account.bytes;
            done=a[30]>0 && a[32]>=Failed && a[33]>=Failed;
        };
        [probe refreshMenu]; [probe refreshMenu];
        NSDate *end=[NSDate dateWithTimeIntervalSinceNow:45];
        while (!done && end.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runMode:NSEventTrackingRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        REQUIRE(done);verifiedAccount=probe->account;const I *a=verifiedAccount.bytes;
        printf("Direct async: Codex bp=%lld/%lld Claude bp=%lld/%lld today=%lld input=%lld cache=%lld output=%lld partial=%lld\n",a[0],a[3],a[6],a[9],a[25],a[26],a[27],a[28],a[31]);
        REQUIRE(a[32]==Reported && a[33]==Reported && a[25]>=0 && a[25]==a[26]+a[28]);
        [probe refreshMenu]; REQUIRE(probe->account==verifiedAccount);probe->usageChanged=nil;
        now=time(NULL);
    }
    for (int i=0;i<2;i++) { @autoreleasepool {
        int w=i?1020:1250, h=i?650:790;
        NSRect frame=NSMakeRect(-20000,-20000,w,h);
        NSWindow *window=[[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        window.alphaValue=0; window.releasedWhenClosed=NO;
        Board *b=[[Board alloc] initWithFrame:NSMakeRect(0,0,w,h)]; b->qa=YES; b->s.masked=1;
        window.contentView=b; [window orderBack:nil];
        REQUIRE(save(b,dir,@"Loading"));
        b->s.busy=0; [b query]; REQUIRE(save(b,dir,@"Offline"));
        [b install:d at:now]; REQUIRE(b->count==(I)d->items.count);
        REQUIRE(save(b,dir,@"Overview"));
        REQUIRE([b click:NSMakePoint(178,39)] && b->theme==0 && b->qaInsight.length);
        NSPanel *panel=settingsPanel(b);panel.alphaValue=0; [panel setFrameOrigin:NSMakePoint(-20000,-20000)];[panel orderBack:nil];
        REQUIRE(captureCard(panel.contentView,dir,@"Settings.png"));
        NSInteger variants=0;
        for (NSView *control in panel.contentView.subviews) if ([control isKindOfClass:NSButton.class]) {
            NSButton *tile=(NSButton *)control;
            REQUIRE(tile.tag==variants && [tile.title isEqual:themeName(variants)]);
            [tile performClick:nil]; REQUIRE(b->theme==variants && tile.state==NSControlStateValueOn);
            if (variants) REQUIRE(save(b,dir,themeName(variants)));
            variants++;
        }
        REQUIRE(variants==4);[panel orderOut:nil];[panel close];
        [b chooseTheme:0]; REQUIRE([b click:NSMakePoint(49,35)] && b->qaInsight.length);
        [b act:30 value:1]; REQUIRE([b->qaInsight containsString:@"programmed in BLOOD for speed"]);
        REQUIRE([b click:NSMakePoint(71,346)] && b->s.tab==4 && b->search.hidden);
        REQUIRE(save(b,dir,@"Cloud"));
        REQUIRE([b click:NSMakePoint(527,82+(h-650)/4+252)] && [b->qaInsight containsString:@"SSH"]);
        REQUIRE([b click:NSMakePoint(w-362,39)] && [b->qaInsight isEqual:@"Integrations"]);
        NSPanel *hubPanel=integrationPanel(b);hubPanel.alphaValue=0;[hubPanel setFrameOrigin:NSMakePoint(-20000,-20000)];[hubPanel orderBack:nil];
        REQUIRE(captureCard(hubPanel.contentView,dir,@"Integrations.png"));
        NSString *prompt=agentInstructions();
        REQUIRE([prompt containsString:@"Hylium Nocturn"] && [prompt containsString:@"--agent doctor"] && [prompt containsString:@"--agent plan"]);
        NSInteger snippets=0, handoffs=0;
        for (NSView *control in hubPanel.contentView.subviews) if ([control isKindOfClass:NSButton.class] && [((NSButton *)control).title isEqual:@"Copy agent instructions"]) {
            NSButton *button=(NSButton *)control;
            // NSView hitTest: takes coordinates in its superview, not the flipped sheet.
            NSPoint center=[button convertPoint:NSMakePoint(NSMidX(button.bounds),NSMidY(button.bounds)) toView:hubPanel.contentView.superview];
            REQUIRE([button.target respondsToSelector:button.action]);
            REQUIRE([hubPanel.contentView hitTest:center]==button);
            NSPasteboard *scratch=[NSPasteboard pasteboardWithUniqueName];
            [hubPanel.contentView setValue:scratch forKey:@"handoffBoard"];
            [button performClick:nil];
            REQUIRE([[scratch stringForType:NSPasteboardTypeString] isEqual:prompt]);
            [scratch releaseGlobally];
            handoffs++;
        }
        for (NSView *control in hubPanel.contentView.subviews) if ([control isKindOfClass:NSButton.class] && control.identifier) {
            NSString *example=integrationSnippet(control.identifier);
            REQUIRE(example.length>20 && ![example containsString:@"__HYLIUM_HOOK__"]);
            if ([control.identifier isEqual:@"claude"] || [control.identifier isEqual:@"cursor"]) {
                NSDictionary *config=[NSJSONSerialization JSONObjectWithData:[example dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                REQUIRE([config[@"hooks"] count]>=2 && [example containsString:@"hooks.py"]);
            }
            snippets++;
        }
        REQUIRE(snippets==7 && handoffs==1);[hubPanel orderOut:nil];[hubPanel close];
        // This synthetic record is never displayed outside offscreen QA or
        // included in the packaged user's own snapshots.
        Remote *test=[Remote new];test->alias=@"private-qa";test->captured=time(NULL);
        test->agents=@[@{@"name":@"private-qa",@"state":@1,@"source":@"custom",@"updated":@(now),@"tokens":@0}];
        [b->fleet->hosts addObject:test];[b->fleet prepare];b.needsDisplay=YES;
        REQUIRE(b->fleet->reporting==1 && b->fleet->working==1 && save(b,dir,@"Fixture-Cloud"));
        REQUIRE([b click:NSMakePoint(401,290)] && [b->qaInsight containsString:@"Tokens   0"] && ![b->qaInsight containsString:@"private-qa"]);
        test->issue=@"Unavailable";[b->fleet prepare];b.needsDisplay=YES;
        REQUIRE(!b->fleet->working && b->fleet->offline==1 && save(b,dir,@"Fixture-Offline"));
        REQUIRE([b click:NSMakePoint(401,290)] && [b->qaInsight containsString:@"Stale"]);
        test->issue=nil;test->agents=@[];test->warnings=1;[b->fleet prepare];
        REQUIRE(!b->fleet->reporting && !b->fleet->working);
        test->warnings=0;[b->fleet prepare];REQUIRE(b->fleet->reporting==1 && !b->fleet->working);
        Remote *mac=[Remote new];mac->captured=time(NULL);
        NSMutableArray *integrations=[NSMutableArray array];
        for (NSString *src in @[@"openclaw",@"claude",@"cursor",@"crewai",@"langgraph",@"autogen",@"python",@"node"]) {
            NSInteger state=(NSInteger[]){1,7,5,2,1,3,6,4}[integrations.count];
            [integrations addObject:@{@"source":src,@"name":@"private-qa",@"state":@(state),@"updated":@(now-integrations.count*24),@"task":@"private-qa"}];
        }
        mac->agents=integrations;b->fleet->local=mac;[b->fleet prepare];b.needsDisplay=YES;
        REQUIRE(b->fleet->working==2 && b->fleet->display.count==8 && save(b,dir,@"Fixture-AgentHub"));
        REQUIRE([b click:NSMakePoint(401,290)] && ![b->qaInsight containsString:@"private-qa"] && [b->qaInsight containsString:@"This Mac"]);
        b->fleet->sourceFilter=@"claude";[b->fleet prepare];b.needsDisplay=YES;
        REQUIRE(b->fleet->display.count==1 && save(b,dir,@"Fixture-Session"));
        REQUIRE([b click:NSMakePoint(401,290)] && [b->qaInsight containsString:@"does not prove work"]);
        [b act:76 value:0];REQUIRE(b->fleet->display.count==2);[b act:76 value:0];
        b->fleet->selection=test;[b->fleet prepare];REQUIRE(b->fleet->display.count==0);
        b->fleet->selection=nil;b->fleet->local=nil;
        [b->fleet->hosts removeAllObjects];[b->fleet prepare];[b act:1 value:0];
        REQUIRE(!b->search.hidden && !b->fleet->metrics);
        key(b,125); key(b,125);
        I cursor=((const dashboard_Entry *)b->entries.bytes)[1].index;
        REQUIRE(b->s.selected==-2-cursor && save(b,dir,@"Keyboard"));
        NSString *focusID=b->snapshot->items[cursor]->identity;
        Snapshot *fresh=[r load:NSHomeDirectory() at:time(NULL) force:YES];
        [b install:fresh at:time(NULL)];
        REQUIRE(b->s.selected<-1 && [fresh->items[-2-b->s.selected]->identity isEqual:focusID]);
        key(b,36); REQUIRE(b->s.selected>=0 && b->search.hidden);
        I first=b->s.selected; key(b,125); REQUIRE(b->s.selected!=first);
        key(b,126); REQUIRE(b->s.selected==first); key(b,53); REQUIRE(b->s.selected==-2-first);
        key(b,119); REQUIRE(b->s.scroll>0); key(b,115); REQUIRE(!b->s.scroll);
        key(b,121); REQUIRE(b->s.scroll>0); key(b,116); REQUIRE(!b->s.scroll); key(b,53);
        [b install:d at:now]; b->nSamples=0;
        REQUIRE([b click:NSMakePoint(310,305)] && b->s.selected>=0); REQUIRE(save(b,dir,@"Inspector"));
        if (i==1) {
            b->s.motion=10; b->s.progress=240; REQUIRE(save(b,dir,@"Slide"));
            b->s.progress=1000; b->s.motion=0; b.needsDisplay=YES;
        }
        REQUIRE([b click:NSMakePoint(w-34,38)] && b->s.selected<0);
        REQUIRE([b click:NSMakePoint(w-438,40)] && b->s.status==1); REQUIRE(save(b,dir,@"Working"));
        REQUIRE(b->count==((const I *)b->totals.bytes)[2]);
        [b act:7 value:0]; b->search.stringValue=@"Working"; [b query];
        REQUIRE(b->count==((const I *)b->totals.bytes)[2]);
        NSData *mask=b->searched; [b install:d at:now];
        REQUIRE(mask && mask==b->searched && b->count==((const I *)b->totals.bytes)[2]);
        REQUIRE([b click:NSMakePoint(72,136)] && b->s.tab==1); [b move:310 rail:NO]; REQUIRE(b->s.scroll==310);
        REQUIRE(save(b,dir,@"Sessions"));
        REQUIRE([b click:NSMakePoint(72,170)] && b->s.tab==2); REQUIRE(save(b,dir,@"Attention"));
        REQUIRE([b click:NSMakePoint(w-438,40)] && b->s.recent==1); REQUIRE(save(b,dir,@"Recent"));
        REQUIRE([b click:NSMakePoint(75,203)] && b->s.tab==3); REQUIRE(save(b,dir,@"Usage"));
        [b install:[r load:NSHomeDirectory() at:time(NULL) force:NO] at:time(NULL)]; REQUIRE(b->nSamples==2);
        REQUIRE(save(b,dir,@"UsageLive"));
        REQUIRE([b click:NSMakePoint(563,37)] && b->s.billing==1);
        b->account=[NSData data]; REQUIRE(save(b,dir,@"CostsWaiting"));
        REQUIRE([insightText(b,46,0) containsString:@"Unavailable"]);
        I plan[12]={0,now,now+60,4700,now-1900,now+120,9800,now-30,now,10000,now,now+30};
        b->account=[NSData dataWithBytes:plan length:sizeof plan];
        REQUIRE([insightText(b,46,0) containsString:@"0.00% used"]);
        REQUIRE([insightText(b,46,1) containsString:@"Stale reading"] && [insightText(b,46,2) containsString:@"has reset"]);
        REQUIRE([insightText(b,46,3) containsString:@"100.00% used"]);
        b->account=qaUsage();b->s.now=time(NULL);
        REQUIRE(b->account.length==AccountLength*sizeof(I));
        b->s.motion=14; b->s.progress=180; REQUIRE(save(b,dir,@"Motion"));
        b->s.motion=0; b->s.progress=1000; REQUIRE(save(b,dir,@"Costs"));
        showInsight(b,44,1,NSMakeRect(450,108,75,24));
        NSView *card=b->info.contentViewController.view;
        REQUIRE(card && NSHeight(card.frame)>90 && NSHeight(card.frame)<h);
        [b addSubview:card];
        NSBitmapImageRep *bitmap=[card bitmapImageRepForCachingDisplayInRect:card.bounds];
        [card cacheDisplayInRect:card.bounds toBitmapImageRep:bitmap];
        NSData *png=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *cardName=[NSString stringWithFormat:@"Estimate-%d.png",w];
        REQUIRE([png writeToFile:[dir stringByAppendingPathComponent:cardName] atomically:YES]);
        [card removeFromSuperview];key(b,53);REQUIRE(!b->info);
        showInsight(b,46,0,NSMakeRect(450,108,75,24));REQUIRE(b->info);
        [b act:11 value:0];REQUIRE(!b->info && !b->s.masked);[b act:11 value:0];
        REQUIRE([b click:NSMakePoint(685,36)] && b->s.billing==2);
        b->providers=nil; REQUIRE(save(b,dir,@"ProvidersLoading"));
        b->providers=readProviders(NSHomeDirectory(),time(NULL));
        REQUIRE(save(b,dir,@"Providers"));
        REQUIRE([b click:NSMakePoint(915,101)] && [b->qaInsight containsString:@"OpenRouter"]);
        showInsight(b,68,0,NSMakeRect(915,101,12,16));
        NSView *setup=b->info.contentViewController.view;
        REQUIRE(setup && setup.frame.size.height<h);
        NSButton *action=nil;
        for (NSView *v in setup.subviews) if ([v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqual:@"Copy sync command"]) action=(NSButton *)v;
        REQUIRE(action && action.target && action.action);
        b->qaInsight=nil;[action performClick:nil];
        REQUIRE([b->qaInsight hasPrefix:@"python3 -I -B '"]);
        REQUIRE([b->qaInsight hasSuffix:@"/Contents/Resources/openrouter_sync.py'"]);
        [b addSubview:setup];
        NSBitmapImageRep *rep=[setup bitmapImageRepForCachingDisplayInRect:setup.bounds];
        [setup cacheDisplayInRect:setup.bounds toBitmapImageRep:rep];
        NSData *shot=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        REQUIRE([shot writeToFile:[dir stringByAppendingPathComponent:([NSString stringWithFormat:@"KeySetup-%d.png",w])] atomically:YES]);
        [setup removeFromSuperview];key(b,53);REQUIRE(!b->info);
        REQUIRE([b click:NSMakePoint(352,335)] && [b->qaInsight containsString:@"OpenRouter"]);
        NSMutableData *example=[b->providers mutableCopy];KeyUsage *k=example.mutableBytes;
        k->captured=now-50;k->daily=0;k->weekly=300000;k->monthly=3150000;k->usage=9500000;
        k->limit=10000000;k->remaining=500000;k->reset=3;k->invalid=0;b->providers=example;
        REQUIRE(save(b,dir,@"Fixture-ProviderKey"));
        REQUIRE([b click:NSMakePoint(280,157)] && [b->qaInsight containsString:@"$0.000000"]);
        REQUIRE([b click:NSMakePoint(410,201)] && [b->qaInsight containsString:@"$9.500000"]);
        k->captured=now-3601; REQUIRE(save(b,dir,@"Fixture-ProviderStale"));
        REQUIRE([insightText(b,68,5) containsString:@"Stale"]);
        for (int p=0;p<10;p++) {ProviderUsage row={.provider=p,.tokens=0,.rows=1};[example appendBytes:&row length:sizeof row];}
        [b move:1800 rail:NO]; REQUIRE(b->s.scroll>0 && save(b,dir,@"Fixture-ProviderScroll"));
        REQUIRE([b click:NSMakePoint(455,36)] && !b->s.billing && !b->s.scroll);
        for (NSUInteger j=0;j<d->items.count;j++) if (((const dashboard_Record *)d->records.bytes)[j].meter>0) {
            [b act:10 value:j]; REQUIRE(save(b,dir,@"Metered")); [b act:10 value:-1]; break;
        }
        REQUIRE([b click:NSMakePoint(72,311)] && b->s.source==2 && b->count==d->codex);
        b->search.stringValue=@"nomatch-test-zx91"; [b query]; REQUIRE(!b->count);
        [b cancelOperation:nil]; REQUIRE(b->count==d->codex);
        [b act:11 value:0]; [b act:8 value:1]; REQUIRE(b->s.project==1);
        [b act:5 value:3]; REQUIRE(b->s.project==1 && b->s.tab==3);
        [b act:11 value:0]; REQUIRE(!b->s.project && b->s.masked);
        [b act:12 value:0]; REQUIRE(b->s.paused && !b->timer);
        // No synthetic telemetry: exercise the actual timer and async reader
        // in an unattached board, with no user-facing window or focus changes.
        if (i==1) {
            Board *live=[[Board alloc] initWithFrame:b.bounds]; live->s.masked=1;
            [live install:d at:time(NULL)];
            __block int completions=0, discoveries=0;
            live->hubChanged=^{ discoveries++; };
            live->usageChanged=^{ completions++; };
            [live refreshMenu]; [live refreshMenu];
            // A menu that is held open must receive the first background read.
            NSDate *trackingEnd=[NSDate dateWithTimeIntervalSinceNow:3];
            while ((!completions || !discoveries) && trackingEnd.timeIntervalSinceNow>0) {
                [NSRunLoop.currentRunLoop runMode:NSEventTrackingRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
            }
            REQUIRE(discoveries==1 && live->fleet->metrics && completions==1 && live->account && !live->providers && !live->timer);
            printf("First agent and account snapshots each delivered once in menu tracking mode\n");
            [live act:1 value:3]; [live act:14 value:1];
            BOOL reduced=NSProcessInfo.processInfo.lowPowerModeEnabled || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
            REQUIRE(reduced ? live->s.progress==1000 : live->s.progress==0);
            NSDate *until=[NSDate dateWithTimeIntervalSinceNow:3];
            BOOL intermediate=NO;
            while ((!live->account || live->s.motion) && until.timeIntervalSinceNow>0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
                if (live->s.progress>0 && live->s.progress<1000) intermediate=YES;
            }
            REQUIRE(live->account.length==AccountLength*sizeof(I) && !live->s.motion && live->s.progress==1000);
            REQUIRE(reduced || intermediate);
            REQUIRE(live->keyUsage.length==sizeof(KeyUsage) && completions==1);
            [live refreshMenu];REQUIRE(completions==1);
            live->usageChanged=nil;
            REQUIRE(!live->providers); [live act:14 value:2];
            NSDate *end=[NSDate dateWithTimeIntervalSinceNow:3];
            while (!live->providers && end.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
            REQUIRE(live->providers.length>=sizeof(KeyUsage)+sizeof(ProviderUsage));
            [live act:1 value:0]; [live act:12 value:0];
            [live refreshMenu]; REQUIRE(!live->inFlight);
            REQUIRE(!live->s.motion && live->s.progress==1000 && !live->timer);
            printf("Async usage reader and %s OK; pause stopped motion\n",reduced?"reduced motion":"intermediate and final timer frames");
        }
        [window orderOut:nil]; [window close];
        printf("%dx%d: masked captures, keyboard, refresh identity, row/dismiss, working, scroll, attention, recent, usage, costs, limits, motion, source, search, project, privacy and pause OK\n",w,h);
    }}
    REQUIRE(detailClicks>0); printf("%lu detail clicks verified via hit testing\n",detailClicks);
    return 0;
}
