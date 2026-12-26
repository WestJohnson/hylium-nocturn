#import "AgentPrefs.h"
#import "Integrations.h"
#include <unistd.h>
#import "Board.h"
#import "Providers.h"
#import "Fleet.h"
#import "Glance.h"
#import "Settings.h"
#import "Usage.h"
#import "Discovery.h"

// Diagnostics report only allowlisted sources and counts, never session labels or IDs.
static int integrationProbe(void) {
    NSString *home=NSProcessInfo.processInfo.environment[@"HOME"] ?: NSHomeDirectory();
    Remote *snapshot=[Remote new];
    if (![snapshot accept:discoverAgents(home,time(NULL)) now:time(NULL)]) return 1;
    NSMutableDictionary *counts=[NSMutableDictionary dictionary];
    for (NSDictionary *row in snapshot->agents) {
        NSString *source=row[@"source"];
        NSMutableDictionary *group=counts[source];
        if (!group) counts[source]=group=[@{@"sessions":@0,@"working":@0,@"known":@0,@"zero":@0} mutableCopy];
        group[@"sessions"]=@([group[@"sessions"] integerValue]+1);
        if ([row[@"state"] isEqual:@1]) group[@"working"]=@([group[@"working"] integerValue]+1);
        if (row[@"tokens"]) group[@"known"]=@([group[@"known"] integerValue]+1);
        if ([row[@"tokens"] isEqual:@0]) group[@"zero"]=@([group[@"zero"] integerValue]+1);
    }
    NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"sources":counts,@"warnings":@(snapshot->warnings)} options:NSJSONWritingSortedKeys error:nil];
    if (!data) return 1;
    fwrite(data.bytes,1,data.length,stdout);putchar('\n');return 0;
}


static int providerProbe(void) {
    NSData *data=readProviders(NSHomeDirectory(),time(NULL));
    const KeyUsage *k=data.bytes;
    printf("stores=%lld warnings=%lld key=%s\n",k->stores,k->warnings,k->invalid?"invalid":!k->captured?"not-synced":k->scanned-k->captured>3600?"stale":"synced");
    const ProviderUsage *r=(const void *)(k+1);
    for (NSUInteger i=0;i<(data.length-sizeof(*k))/sizeof(*r);i++) {
        printf("%s rows=%lld calls=%lld tokens=%lld estimateMicroUSD=%lld recordedMicroUSD=%lld included=%lld\n",
            providerName(r[i].provider).UTF8String,r[i].rows,r[i].calls,r[i].tokens,r[i].estimate,r[i].actual,r[i].included);
    }
    return 0;
}
static int meterProbe(void) {
    time_t now=time(NULL); Snapshot *d=[[Reader new] load:NSHomeDirectory() at:now force:YES];
    dashboard_State s={.now=now}; dashboard_Summary m={0};
    dashboard_measure(&s,d->records.bytes,d->items.count,d->meters.bytes,d->meters.length/sizeof(dashboard_Meter),&m); checked();
    NSData *account=readWithPlans(NSHomeDirectory(),now); const I *a=account.bytes;
    printf("Hermes sessions=%lld input=%lld output=%lld cacheRead=%lld cacheWrite=%lld reasoning=%lld estimates=%lld estimateMicros=%lld recorded=%lld recordedMicros=%lld included=%lld\n",m.count,m.input,m.output,m.read,m.write,m.reasoning,m.estimated,m.estimate,m.billed,m.actual,m.included);
    printf("Codex today=%lld input=%lld cached=%lld output=%lld equivalentMicros=%lld scanUnix=%lld\n",a[25],a[26],a[27],a[28],a[29],a[30]);
    printf("partial=%lld CodexStatus=%lld ClaudeStatus=%lld\n",a[31],a[32],a[33]);
    for (int i=0;i<4;i++) printf("%s %s basisPoints=%lld captured=%lld reset=%lld\n",i<2?"Codex":"Claude",i%2?"weekly":"5h",a[3*i],a[3*i+1],a[3*i+2]);
    return 0;
}
static int probe(void) {
    double before=NSProcessInfo.processInfo.systemUptime;
    time_t now=time(NULL);
    Reader *reader=[Reader new];
    Snapshot *d=[reader load:NSHomeDirectory() at:now force:YES];
    NSUInteger n=d->items.count, len=32+d->bots.count+2*d->projects.count;
    dashboard_State s={.now=now,.bots=d->bots.count};
    I *t=calloc(len,sizeof(I)), counts[3][8]={0}, known[3]={0};
    dashboard_Entry *entries=calloc(MAX(n,1),sizeof(*entries));
    I size=dashboard_query(&s,d->records.bytes,n,entries,n,t,len); checked();
    if (size!=(I)n) return 70;
    const dashboard_Record *p=d->records.bytes;
    for (I j=0;j<size;j++) {
        dashboard_Record r=p[entries[j].index]; counts[r.source][entries[j].status]++;
        if (r.tokens>=0) known[r.source]++;
    }
    double elapsed=(NSProcessInfo.processInfo.systemUptime-before)*1000;
    for (I src=1;src<=2;src++) {
        I *c=counts[src];
        printf("%s sessions=%lld known=%lld tokens=%lld\nWorking=%lld Blocked=%lld Error=%lld Stale=%lld Idle=%lld Finished=%lld Unknown=%lld\n",
               src==1?"Hermes":"Codex",src==1?d->hermes:d->codex,known[src],t[src==1?9:11],c[1],c[2],c[3],c[4],c[5],c[6],c[7]);
    }
    printf("profiles=%zu warnings=%lld\nRead in %.2f ms\n",(size_t)d->bots.count,d->warnings,elapsed);
    free(t);free(entries);
    return d->hermes<0 || d->codex<0 ? 1:0;
}

static NSImage *menuMark(void) {
    NSImage *image=[[NSImage alloc] initWithSize:NSMakeSize(20,18)];
    for (NSString *name in @[@"HyliumMenu",@"HyliumMenu@2x"]) {
        NSString *path=[NSBundle.mainBundle pathForResource:name ofType:@"png"];
        NSImageRep *rep=path?[NSBitmapImageRep imageRepWithContentsOfFile:path]:nil;
        if (!rep) return nil;
        rep.size=image.size; [image addRepresentation:rep];
    }
    image.template=YES;
    return image;
}

BOOL verifyCard(GlanceView *card, Board *board, NSString *dir);
NSData *qaUsage(void);

@interface Delegate : NSObject <NSApplicationDelegate,NSWindowDelegate,NSMenuDelegate> {
    NSStatusItem *status;
    GlanceView *glance;
    NSWindow *window;
    NSPanel *preferences;
    Board *board;
    NSRect savedFrame;
    BOOL detached;
}
@end
@implementation Delegate
- (void)front {
    [NSApp unhide:nil]; [NSApp activate];
    if (!window) {detached=NO;[self present];}
    if (window.miniaturized) [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil];
}
- (void)cloud:(id)sender { (void)sender;[board act:1 value:4]; }
- (void)agentSetup:(id)sender { (void)sender;[self front];[preferences orderOut:nil]; showIntegrations(board); }
- (void)settings:(id)sender {
    (void)sender;
    if (!preferences) preferences=settingsPanel(board);
    [preferences makeKeyAndOrderFront:nil];
}
- (void)route:(NSMenuItem *)item {
    if (item.tag==13 && !(board->s.tab==3 && board->s.billing==1)) [board loadUsage:YES];
    if (item.tag==12 || item.tag==13) { [board act:item.tag value:0];return; }
    if (item.tag==11) { [self mask:nil];return; }
    if (!board->qa) [self front];
    if (item.tag==7) [self activity:nil];
    else if (item.tag==5) { [board act:1 value:0]; [board act:7 value:1]; }
    else if (item.tag==6) [self providers:nil];
    else if (item.tag==3) [self costs:nil];
    else if (item.tag>=0 && item.tag<=4) [board act:1 value:item.tag];
}
- (void)updateHub:(NSMenu *)menu {
    Fleet *fleet=board->fleet;
    [menu itemWithTag:4].title=fleet->metrics?[NSString stringWithFormat:@"Agent hub    %@ working · %lu issue%@",fleet->reporting?@(fleet->working):@"—",fleet->offline,fleet->offline==1?@"":@"s"]:@"Agent hub…";
}
- (void)updateGlance:(NSMenu *)menu {
    dashboard_StatusFacts facts={0,0,-1};
    if (board->snapshot) {
        dashboard_facts(&board->s,board->snapshot->records.bytes,board->snapshot->items.count,&facts); checked();
    }
    BOOL available=board->snapshot && (board->s.hermes>=0 || board->s.codex>=0);
    [menu itemWithTag:5].title=[NSString stringWithFormat:@"Working locally    %@",available?@(facts.working):@"—"];
    [menu itemWithTag:2].title=[NSString stringWithFormat:@"Needs attention    %@",available?@(facts.attention):@"—"];
    [self updateHub:menu];
    NSString *date=board->snapshot?[NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:board->s.now] dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle]:@"—";
    [menu itemWithTag:21].title=[NSString stringWithFormat:@"Local sessions  ·  %@",date];
    glance.theme=board->theme;
    [glance updateAccount:board->account key:board->keyUsage hermes:facts.hermes now:time(NULL) paused:board->s.paused];
}
- (void)menuWillOpen:(NSMenu *)menu {
    __weak Delegate *weak=self;
    __weak NSMenu *shown=menu;
    board->hubChanged=^{ [weak updateHub:shown]; };
    board->usageChanged=^{ [weak updateGlance:shown]; };
    [board refreshMenu];
}
- (void)menuDidClose:(NSMenu *)menu { (void)menu; board->usageChanged=nil;board->hubChanged=nil; }
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    void (^link)(NSString *,NSString *,NSInteger)=^(NSString *title,NSString *icon,NSInteger tag){
        NSMenuItem *row=[menu addItemWithTitle:title action:@selector(route:) keyEquivalent:@""];
        row.tag=tag;row.target=self;
        row.image=[[NSImage imageWithSystemSymbolName:icon accessibilityDescription:nil] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium]];
    };
    if (!glance) {
        NSSize size=[GlanceView preferredSize];
        glance=[[GlanceView alloc] initWithFrame:NSMakeRect(0,0,size.width,size.height)];
        __weak Delegate *weak=self;
        glance.route=^(NSInteger tag){
            NSMenuItem *target=[NSMenuItem new];target.tag=tag;[weak route:target];
        };
    }
    NSMenuItem *card=[NSMenuItem new];card.view=glance;[menu addItem:card];
    link(@"Open dashboard",@"rectangle.on.rectangle",-1);
    link(@"Working locally",@"waveform",5);
    link(@"Needs attention",@"exclamationmark.circle",2);
    [board->fleet prepare];
    link(@"Agent hub",@"network",4);
    link(@"Token activity",@"chart.xyaxis.line",7);
    link(@"Costs & limits",@"chart.bar",3);
    link(@"Providers & OpenRouter",@"arrow.triangle.branch",6);
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *stamp=[NSMenuItem sectionHeaderWithTitle:@"Local sessions"];stamp.tag=21;[menu addItem:stamp];
    [self updateGlance:menu];
    link(@"Refresh now",@"arrow.clockwise",13);
    link(board->s.paused?@"Resume monitoring":@"Pause monitoring",board->s.paused?@"play":@"pause",12);
    link(board->s.masked?@"Show labels":@"Hide labels",board->s.masked?@"eye":@"eye.slash",11);
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Quit Hylium Nocturn" action:@selector(terminate:) keyEquivalent:@"q"].target=NSApp;
}
- (void)find:(id)sender { (void)sender; if (!board->search.hidden) [window makeFirstResponder:board->search]; }
- (void)showUsage:(I)page {
    // Select the destination before changing tabs so a previously visited
    // provider table cannot trigger a database scan on the way to Activity.
    board->s.billing=page;
    [board act:1 value:3];
}
- (void)activity:(id)sender { (void)sender; [self showUsage:0]; }
- (void)providers:(id)sender { (void)sender; [self showUsage:2]; }
- (void)costs:(id)sender { (void)sender; [self showUsage:1]; }
- (void)work:(id)sender { (void)sender; [board act:4 value:0]; }
- (void)projects:(id)sender { (void)sender; if (board->s.selected<0 && board->s.tab<3) [board act:22 value:0]; }
- (void)reload:(id)sender { (void)sender; [board act:13 value:0]; }
- (void)mask:(id)sender { (void)sender; [board act:11 value:0]; }
- (void)power:(NSNotification *)note { (void)note; [board schedule]; }
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    NSMenu *menu=[NSMenu new];
    NSMenu *app=[NSMenu new]; [menu addItemWithTitle:@"Hylium Nocturn" action:nil keyEquivalent:@""].submenu=app;
    [app addItemWithTitle:@"Agent setup…" action:@selector(agentSetup:) keyEquivalent:@""].target=self;
    [app addItemWithTitle:@"Settings…" action:@selector(settings:) keyEquivalent:@","].target=self;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Hide Hylium Nocturn" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Quit Hylium Nocturn" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenu *edit=[[NSMenu alloc] initWithTitle:@"Edit"]; [menu addItemWithTitle:@"Edit" action:nil keyEquivalent:@""].submenu=edit;
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSMenu *view=[[NSMenu alloc] initWithTitle:@"View"]; [menu addItemWithTitle:@"View" action:nil keyEquivalent:@""].submenu=view;
    [view addItemWithTitle:@"Find Sessions" action:@selector(find:) keyEquivalent:@"f"].target=self;
    [view addItemWithTitle:@"Working Only" action:@selector(work:) keyEquivalent:@"l"].target=self;
    [view addItemWithTitle:@"Filter by Project" action:@selector(projects:) keyEquivalent:@"p"].target=self;
    [view addItemWithTitle:@"Toggle Privacy" action:@selector(mask:) keyEquivalent:@"k"].target=self;
    [view addItemWithTitle:@"Token Activity" action:@selector(activity:) keyEquivalent:@"t"].target=self;
    [view addItemWithTitle:@"Providers and OpenRouter" action:@selector(providers:) keyEquivalent:@""].target=self;
    [view addItemWithTitle:@"Costs and Limits" action:@selector(costs:) keyEquivalent:@"u"].target=self;
    [view addItemWithTitle:@"Refresh" action:@selector(reload:) keyEquivalent:@"r"].target=self;
    [view addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [view addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    NSMenuItem *cloud=[view addItemWithTitle:@"Agent Hub" action:@selector(cloud:) keyEquivalent:@"c"];
    cloud.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;cloud.target=self;
    NSApp.mainMenu=menu;
    board=[[Board alloc] initWithFrame:NSMakeRect(0,0,1250,790)];
    board->s.masked=[NSUserDefaults.standardUserDefaults boolForKey:@"HyliumPrivacy"];
    board->theme=MAX(0,MIN(3,[NSUserDefaults.standardUserDefaults integerForKey:@"HyliumAppearance"]));
    board->onlinePlans=![NSProcessInfo.processInfo.arguments containsObject:@"--local-only"];
    if (board->onlinePlans) [board->fleet restore];
    [board->fleet prepare];
    status=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    status.button.image=menuMark();status.button.toolTip=@"Hylium Nocturn · Agent workspace";
    [status.button setAccessibilityLabel:@"Hylium Nocturn agent dashboard"];
    if (!status.button.image) status.button.title=@"Hylium Nocturn";
    status.menu=[NSMenu new];status.menu.delegate=self;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(power:) name:NSProcessInfoPowerStateDidChangeNotification object:nil];
    [board refresh:NO];
    if (!NSApp.hidden) [self present];
}
- (void)present {
    if (window) return;
    window=[[NSWindow alloc] initWithContentRect:board.bounds styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskResizable|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:YES];
    window.title=@"Hylium Nocturn · Agent Dashboard"; window.contentMinSize=NSMakeSize(1020,650);
    window.backgroundColor=ink(0); window.releasedWhenClosed=NO;
    window.contentView=board; window.delegate=self;
    if (NSIsEmptyRect(savedFrame)) [window center]; else [window setFrame:savedFrame display:NO];
    if (board->qa) {
        window.alphaValue=0; [window setFrameOrigin:NSMakePoint(-20000,-20000)]; [window orderBack:nil];
    } else [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:board];
    board.needsDisplay=YES; [board schedule];
}
- (void)applicationDidHide:(NSNotification *)n {
    (void)n;
    [board schedule];
    if (!window || window.miniaturized || (window.styleMask & NSWindowStyleMaskFullScreen)) return;
    // Retain the board and data, but not the window server's Retina surfaces.
    savedFrame=window.frame; detached=YES;
    window.delegate=nil; [window orderOut:nil]; window.contentView=nil; [window close]; window=nil;
}
- (void)applicationDidUnhide:(NSNotification *)n {
    (void)n; detached=NO; [self present]; [board schedule];
}
- (BOOL)verifyWindowLifecycle:(NSString *)dir {
    board=[[Board alloc] initWithFrame:NSMakeRect(0,0,1020,650)];
    board->qa=YES; board->s.masked=1;
    [board install:[board->reader load:NSHomeDirectory() at:time(NULL) force:YES] at:time(NULL)];
    [board act:1 value:1]; [board move:124 rail:NO];
    if (board->count<5) return NO;
    [board act:10 value:((const dashboard_Entry *)board->entries.bytes)[2].index];
    I selected=board->s.selected;
    for (int i=0;i<2;i++) { @autoreleasepool {
        [self applicationDidUnhide:[NSNotification notificationWithName:NSApplicationDidUnhideNotification object:NSApp]];
        board->hits.length=0;
        NSBitmapImageRep *bitmap=[board bitmapImageRepForCachingDisplayInRect:board.bounds];
        [board cacheDisplayInRect:board.bounds toBitmapImageRep:bitmap];
        if (!window || window.contentView!=board) {fputs("missing restored view\n",stderr); return NO;}
        if (!board->hits.length) {fputs("no hit map\n",stderr); return NO;}
        if (board->s.scroll!=124 || board->s.selected!=selected || board->s.tab!=1) {fputs("state not preserved\n",stderr); return NO;}
        [self applicationDidHide:[NSNotification notificationWithName:NSApplicationDidHideNotification object:NSApp]];
        if (window || board.window || board->timer) {fputs("window still attached\n",stderr); return NO;}
    }}
    NSImage *mark=menuMark(); if (!mark.isTemplate || !mark.isValid || mark.size.width!=20 || mark.representations.count!=2) return NO;
    NSMenu *testMenu=[NSMenu new];[self menuNeedsUpdate:testMenu];
    if (testMenu.numberOfItems<11 || ![testMenu itemWithTitle:@"Providers & OpenRouter"] || ![testMenu itemWithTitle:@"Costs & limits"] || ![testMenu itemWithTitle:@"Refresh now"]) return NO;
    if ([testMenu itemAtIndex:0].view!=glance || ![testMenu itemWithTag:7]) return NO;
    [self menuWillOpen:testMenu];
    if (!board->usageChanged) return NO;
    board->account=qaUsage();
    board->keyUsage=readKeyUsage(NSHomeDirectory(),time(NULL));
    board->usageChanged();
    [self menuDidClose:testMenu];
    if (board->usageChanged || board->hubChanged) return NO;
    [self menuNeedsUpdate:testMenu];
    if ([testMenu itemAtIndex:0].view!=glance) return NO;
    [testMenu itemAtIndex:0].view=nil;
    if (!verifyCard(glance,board,dir)) return NO;
    puts("Menu-bar template, card states, snapshot lifecycle and usage routes verified");
    puts("Offscreen window release/restore twice: state and click targets retained");
    return YES;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app;
    if (!visible && !window && !NSApp.hidden) { detached=NO; [self present]; }
    return YES;
}
- (void)windowDidChangeOcclusionState:(NSNotification *)n { (void)n; [board schedule]; }
- (void)windowDidMiniaturize:(NSNotification *)n { (void)n; [board schedule]; }
- (void)windowDidDeminiaturize:(NSNotification *)n { (void)n; [board schedule]; }
- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (sender==window && status.button) { [NSApp hide:nil];return NO; }
    return YES;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a {(void)a;return !detached && !status.button;}
@end

int renderQA(NSString *dir);
// Agent mode never constructs a window, starts a monitor or launches a shell.
static int agentCommand(int argc,const char *argv[]) {
    NSString *script=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Integrations/nocturn.py"];
    char **args=calloc((size_t)argc+3,sizeof(*args));
    if (args && script.length && [NSFileManager.defaultManager isReadableFileAtPath:script]) {
        args[1]="-I";args[2]="-B";args[3]=(char *)script.fileSystemRepresentation;
        for (int i=2;i<argc;i++) args[i+2]=(char *)argv[i];
        for (NSString *python in @[@"/opt/homebrew/bin/python3",@"/usr/local/bin/python3",@"/usr/bin/python3"]) {
            args[0]=(char *)python.fileSystemRepresentation;
            execv(args[0],args);
        }
    }
    free(args);
    puts("{\"ok\":false,\"version\":1,\"error\":\"setup_kit_or_python_missing\"}");
    return 2;
}
int main(int argc,const char *argv[]) {
    @autoreleasepool {
        if (argc>=2 && !strcmp(argv[1],"--agent")) return agentCommand(argc,argv);
        if (argc>=2 && !strcmp(argv[1],"--agent-preferences")) return argc==2?nocturnPreferences():2;
        blood_thread_enter(); checked();
        int result=0;
        if (argc==2 && !strcmp(argv[1],"--check")) result=probe();
        else if (argc==2 && !strcmp(argv[1],"--integrations")) result=integrationProbe();
        else if (argc==2 && !strcmp(argv[1],"--providers")) result=providerProbe();
        else if (argc==2 && !strcmp(argv[1],"--meter")) result=meterProbe();
        else {
            [NSApplication sharedApplication]; NSApp.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
            if (argc==3 && (!strcmp(argv[1],"--render-qa") || !strcmp(argv[1],"--render-live"))) {
                [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited]; result=renderQA(@(argv[2]));
                if (!result && ![[Delegate new] verifyWindowLifecycle:@(argv[2])]) result=3;
            } else {
                __attribute__((objc_precise_lifetime)) Delegate *delegate=[Delegate new]; NSApp.delegate=delegate; [NSApp run];
            }
        }
        blood_thread_leave(); return result;
    }
}