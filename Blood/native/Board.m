#import "Board.h"
#import "Usage.h"
#import "Providers.h"
#import "Fleet.h"
#import "Backdrop.h"
#import "Insights.h"

// Menu tracking runs in a nested event loop. Deliver even the first uncached
// read while the menu is still down, not after the user clicks away.
static void deliver(void (^block)(void)) {
    CFRunLoopRef loop=CFRunLoopGetMain();
    CFRunLoopPerformBlock(loop,kCFRunLoopCommonModes,block);
    CFRunLoopWakeUp(loop);
}
void checked(void) {
    int error=blood_last_trap_code();
    if (error) { fprintf(stderr,"Dashboard engine trap %d\n",error); exit(70); }
}
static NSArray *states(void) {return @[@"All states",@"Working",@"Blocked",@"Error",@"Stale",@"Idle",@"Finished",@"Unknown"];}
static NSArray *sources(void) {return @[@"All sources",@"OMH · Hermes",@"Codex"];}
static I rebind(I value,NSArray *old,NSArray *names) {
    if (!value || value>(I)old.count) return 0;
    NSInteger i=[names indexOfObject:old[value-1]];
    return i==NSNotFound?0:i+1;
}
@implementation Board {
    CGFloat drift;
    BOOL queuedRefresh, suspended, requesting, retryUsage;
    time_t accountAt, providersAt, planAt[2];
    dispatch_queue_t planQueue;
    I windows[12], planState[2];
    BOOL providerPending, retryProviders;
    NSTimer *motionTimer;
    NSTrackingArea *tracking;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        fleet=[[Fleet alloc] initWithBoard:self];
        reader=[Reader new]; tips=[NSMutableArray array]; hits=[NSMutableData data]; entries=[NSMutableData data]; totals=[NSMutableData data];
        s=(dashboard_State){.selected=-1,.hermes=-1,.codex=-1,.now=time(NULL),.busy=1,.progress=1000};
        search=[[NSSearchField alloc] initWithFrame:NSMakeRect(frame.size.width-371,24,220,32)];
        search.controlSize=NSControlSizeLarge; search.font=[NSFont systemFontOfSize:13]; search.delegate=self;
        search.placeholderString=@"Search sessions"; search.sendsSearchStringImmediately=YES;
        search.autoresizingMask=NSViewMinXMargin|NSViewMinYMargin;
        [self addSubview:search];
        for (int i=0;i<4;i++) windows[i*3]=-1;
        [self query];
    }
    return self;
}
- (void)details:(NSString *)title body:(NSString *)body anchor:(NSRect)rect {
    [info close];
    if (qa) {qaInsight=[title stringByAppendingFormat:@"\n%@",body];return;}
    if (!self.window.visible) return;
    NSViewController *vc=[NSViewController new];
    NSTextField *heading=[NSTextField labelWithString:title]; heading.font=[NSFont systemFontOfSize:18 weight:NSFontWeightSemibold];heading.textColor=ink(6);
    heading.lineBreakMode=NSLineBreakByTruncatingTail;
    NSTextField *copy=[NSTextField wrappingLabelWithString:body]; copy.font=[NSFont systemFontOfSize:13]; copy.textColor=ink(4);
    CGFloat height=ceil([copy.cell cellSizeForBounds:NSMakeRect(0,0,316,CGFLOAT_MAX)].height)+6;
    CGFloat visible=MIN(360,height);
    NSView *view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,360,visible+76)];view.wantsLayer=YES;view.layer.backgroundColor=ink(2).CGColor;
    heading.frame=NSMakeRect(20,visible+31,320,26);[view addSubview:heading];
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(20,16,325,visible)];
    copy.frame=NSMakeRect(0,0,316,height);scroll.drawsBackground=NO;scroll.hasVerticalScroller=height>visible;
    scroll.documentView=copy;[view addSubview:scroll];[copy scrollPoint:NSMakePoint(0,copy.isFlipped?0:height)];
    vc.view=view;info=[NSPopover new];info.behavior=NSPopoverBehaviorTransient;info.contentViewController=vc;
    info.animates=!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    [info showRelativeToRect:rect ofView:self preferredEdge:NSMaxYEdge];
}
- (void)chooseTheme:(NSInteger)index {
    if (index<0 || index>3) return;
    theme=index;closeInsight(self);
    if (!qa) [NSUserDefaults.standardUserDefaults setInteger:index forKey:@"HyliumAppearance"];
    self.needsDisplay=YES;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (tracking) [self removeTrackingArea:tracking];
    tracking=[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect|NSTrackingMouseEnteredAndExited owner:self userInfo:nil];
    [self addTrackingArea:tracking];
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
    const Target *t=hits.bytes;
    for (NSInteger i=hits.length/sizeof(Target);i>0;i--) if (NSPointInRect(p,t[i-1].rect)) {
        if (t[i-1].event) [NSCursor.pointingHandCursor set]; else [NSCursor.arrowCursor set];return;
    }
    [NSCursor.arrowCursor set];
}
- (void)mouseExited:(NSEvent *)event {(void)event;[NSCursor.arrowCursor set];}
- (void)stopMotion {
    [motionTimer invalidate]; motionTimer=nil; s.progress=1000; s.motion=0;
}
- (void)animate:(I)kind {
    [self stopMotion];
    if (qa || suspended || s.paused || NSProcessInfo.processInfo.lowPowerModeEnabled || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;
    s.motion=kind; s.progress=0;
    NSTimeInterval started=NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval duration=kind==10?.235:s.tab==3?.36:.24;
    __weak Board *weak=self;
    motionTimer=[NSTimer scheduledTimerWithTimeInterval:1./60 repeats:YES block:^(NSTimer *t){
        Board *b=weak; if (!b) { [t invalidate]; return; }
        b->s.progress=(NSProcessInfo.processInfo.systemUptime-started)*1000/duration;
        if (b->s.progress>=1000) [b stopMotion];
        b.needsDisplay=YES;
    }];
    self.needsDisplay=YES;
}
- (void)requestProviders:(BOOL)force {
    if (qa || (s.paused && !force)) return;
    if (providerPending) { if (force) retryProviders=YES; return; }
    time_t now=time(NULL);
    if (!force && providers && now>=providersAt && now-providersAt<60) return;
    providerPending=YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        NSData *observed=readProviders(NSHomeDirectory(),now);
        deliver(^{
            self->providerPending=NO;
            if (!self->s.paused || force) {
                self->providers=observed; self->providersAt=now;
                if (now>=self->accountAt && observed.length>=sizeof(KeyUsage)) {
                    self->keyUsage=[observed subdataWithRange:NSMakeRange(0,sizeof(KeyUsage))];
                    if (self->usageChanged) self->usageChanged();
                }
                if (self->s.tab==3 && self->s.billing==2 && !self->suspended) self.needsDisplay=YES;
            }
            if (self->retryProviders) {self->retryProviders=NO; [self requestProviders:YES];}
        });
    }});
}
- (void)requestAccount:(BOOL)force {
    if (s.tab==3 && s.billing==2) { [self requestProviders:force];return; }
    if (s.tab==3 && s.billing==1) [self loadUsage:force];
}
- (void)publishUsage:(NSData *)daily {
    NSMutableData *merged=[daily mutableCopy] ?: [NSMutableData dataWithLength:AccountLength*sizeof(I)];
    I *values=merged.mutableBytes;
    if (!daily) for (int i=DailyStart;i<Partial;i++) values[i]=-1;
    memcpy(values,windows,sizeof windows);
    memcpy(values+PlanStatus,planState,sizeof planState);
    account=merged;
    if (usageChanged) usageChanged();
    if (s.tab==3 && s.billing==1 && !suspended) self.needsDisplay=YES;
}
- (void)requestLimits:(BOOL)force {
    if (!onlinePlans) return;
    // The two CLIs are transient but large. Do not overlap their peak memory.
    if (!planQueue) planQueue=dispatch_queue_create("local.hylium.usage",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));
    time_t now=time(NULL);
    for (NSInteger provider=0;provider<2;provider++) {
        if (planState[provider]==Fetching) continue;
        time_t age=now-planAt[provider];
        BOOL reset=NO;
        for (int w=0;w<2;w++) {
            I until=windows[provider*6+w*3+2];
            if (until>planAt[provider] && until<=now) reset=YES;
        }
        if (age>=0 && age<(force?30:planState[provider]==Failed?90:reset?30:300)) continue;
        planState[provider]=Fetching;
        dispatch_async(planQueue,^{ @autoreleasepool {
            I result[6];
            BOOL ok=fetchPlan(provider,NSHomeDirectory(),time(NULL),result);
            NSData *sample=[NSData dataWithBytes:result length:sizeof result];
            deliver(^{
                if (self->s.paused && !force) {self->planState[provider]=NotRequested;self->planAt[provider]=0;return;}
                self->planAt[provider]=time(NULL);
                self->planState[provider]=ok?Reported:Failed;
                memcpy(self->windows+6*provider,sample.bytes,sample.length);
                [self publishUsage:self->account];
            });
        }});
    }
    if (account && (planState[0]==Fetching || planState[1]==Fetching)) [self publishUsage:account];
}
- (void)loadUsage:(BOOL)force {
    if (qa || (s.paused && !force)) return;
    [self requestLimits:force];
    if (requesting) { if (force) retryUsage=YES; return; }
    time_t now=time(NULL);
    if (!force && account && now>=accountAt && now-accountAt<60 && [NSCalendar.currentCalendar isDateInToday:[NSDate dateWithTimeIntervalSince1970:accountAt]]) return;
    requesting=YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        blood_thread_enter(); checked();
        NSData *observed=readAccount(NSHomeDirectory(),now);
        NSData *key=readKeyUsage(NSHomeDirectory(),now);
        blood_thread_leave();
        deliver(^{
            self->requesting=NO;
            if (!self->s.paused || force) {
                self->accountAt=now;
                if (now>=self->providersAt) self->keyUsage=key;
                [self publishUsage:observed];
            }
            if (self->retryUsage) { self->retryUsage=NO; [self loadUsage:YES]; }
        });
    }});
}
- (BOOL)isFlipped {return YES;}
- (BOOL)isOpaque {return YES;}
- (BOOL)acceptsFirstResponder {return YES;}
- (void)drawRect:(NSRect)rect {
    (void)rect; s.width=self.bounds.size.width; s.height=self.bounds.size.height;
    [self clamp]; paint(self);
}
- (void)clamp {
    I height=self.bounds.size.height;
    I limit=s.tab==4?(I)fleet->display.count*62-height+310:count*62-height+(s.tab==0?300:172);
    if (s.tab==3 && s.billing==2) limit=MAX(0,(I)providers.length-(I)sizeof(KeyUsage))/(I)sizeof(ProviderUsage)*40-height+331;
    s.scroll=MAX(0,MIN(s.scroll,limit));
    s.rail=MAX(0,MIN(s.rail,s.bots*33-height+474));
}
- (void)move:(I)amount rail:(BOOL)rail {
    if (s.selected>=0) return;
    if (rail) s.rail+=amount; else if (s.tab!=3 || s.billing==2) s.scroll+=amount;
    [self clamp]; self.needsDisplay=YES;
}
- (void)scrollWheel:(NSEvent *)event {
    NSPoint point=[self convertPoint:event.locationInWindow fromView:nil];
    drift-=event.scrollingDeltaY*(event.hasPreciseScrollingDeltas?1:22);
    I shift=drift; drift-=shift;
    if (shift) [self move:shift rail:point.x<208];
}
- (void)keyDown:(NSEvent *)e {
    if (e.keyCode==53) { [self cancelOperation:self]; return; }
    BOOL closed=s.selected<0;
    I used=dashboard_key(&s,entries.bytes,count,e.keyCode==76?36:e.keyCode); checked();
    if (!used) { [super keyDown:e]; return; }
    if (closed && s.selected>=0) [self animate:10];
    search.hidden=s.selected>=0;
    self.needsDisplay=YES;
}
- (void)cancelOperation:(id)sender {
    (void)sender;
    if (info.shown || (qa && info)) {closeInsight(self);return;}
    if (s.selected>=0) [self act:10 value:-2-s.selected];
    else if (s.selected < -1) { s.selected=-1; self.needsDisplay=YES; }
    else { search.stringValue=@""; s.scroll=0; [self query]; [self.window makeFirstResponder:self]; }
}
- (void)controlTextDidChange:(NSNotification *)note {(void)note; s.selected=-1; s.scroll=0; [self query];}
- (void)query {
    NSUInteger n=snapshot?snapshot->items.count:0;
    entries.length=sizeof(dashboard_Entry)*n;
    totals.length=sizeof(I)*(32+s.bots+2*(snapshot?snapshot->projects.count:0));
    searched=nil;
    NSString *term=search.stringValue;
    if (term.length && n) {
        searched=snapshot->records.mutableCopy;
        dashboard_Record *p=searched.mutableBytes;
        NSArray *labels=states(), *sourceLabels=sources();
        I mask=0;
        for (I i=1;i<8;i++) if ([labels[i] localizedCaseInsensitiveContainsString:term]) mask|=1LL<<i;
        BOOL hermes=[sourceLabels[1] localizedCaseInsensitiveContainsString:term];
        BOOL codex=[sourceLabels[2] localizedCaseInsensitiveContainsString:term];
        for (Metadata *m in snapshot->items) {
            BOOL match=[m->model localizedCaseInsensitiveContainsString:term] || (p->source==1?hermes:codex) ||
                (!s.masked && ([m->agent localizedCaseInsensitiveContainsString:term] || [m->task localizedCaseInsensitiveContainsString:term] || [m->project localizedCaseInsensitiveContainsString:term]));
            p->searched=match?1:mask;
            p++;
        }
    }
    [self rankRows];
}
- (void)rankRows {
    NSUInteger n=snapshot?snapshot->items.count:0;
    count=dashboard_query(&s,n?(searched ?: snapshot->records).bytes:NULL,n,entries.mutableBytes,n,totals.mutableBytes,totals.length/sizeof(I));
    checked(); if (count<0) exit(70);
    search.placeholderString=s.masked?@"Search models or states":@"Search sessions";
    search.hidden=s.tab>=3 || s.selected>=0;
    [self clamp]; self.needsDisplay=qa || !suspended;
}
- (void)install:(Snapshot *)data at:(time_t)now {
    BOOL first=snapshot==nil;
    BOOL same=snapshot==data;
    I deadline=same?((const I *)totals.bytes)[27]:0;
    BOOL reusable=same && now>=s.now && (!deadline || now<deadline);
    if (same) {
        if (nSamples==60) { memmove(samples,samples+1,59*sizeof(I)); nSamples--; }
        // Identical snapshot: no per-row ID lookups or counter allocation.
        const dashboard_Record *rows=data->records.bytes;
        I value=-1;
        for (NSUInteger i=0;i<data->items.count;i++) if (rows[i].tokens>=0) {value=0; break;}
        samples[nSamples++]=value;
    } else if (snapshot) {
        NSUInteger n=data->items.count;
        const dashboard_Record *old=snapshot->records.bytes;
        NSMutableData *aligned=[NSMutableData dataWithLength:sizeof(I)*n];
        I *previous=aligned.mutableBytes;
        for (Metadata *m in data->items) {
            NSNumber *index=snapshot->indices[m->identity];
            *previous++=index?old[index.unsignedIntegerValue].tokens:-1;
        }
        I diff=dashboard_delta(data->records.bytes,n,aligned.bytes,n); checked();
        if (nSamples==60) {memmove(samples,samples+1,59*sizeof(I)); nSamples--;}
        samples[nSamples++]=diff;
        if (data!=snapshot) {
            s.project=rebind(s.project,snapshot->projects,data->projects);
            s.bot=rebind(s.bot,snapshot->bots,data->bots);
            if (s.selected!=-1) {
                BOOL open=s.selected>=0;
                I oldIndex=open?s.selected:-2-s.selected;
                NSNumber *index=data->indices[snapshot->items[oldIndex]->identity];
                s.selected=index?(open?index.longLongValue:-2-index.longLongValue):-1;
            }
        }
    }
    if (account && accountAt>0 && accountAt<data->midnight) {account=nil;accountAt=0;}
    snapshot=data; s.now=now; s.hermes=data->hermes; s.codex=data->codex; s.bots=data->bots.count; s.warnings=data->warnings; s.busy=0;
    reads++;
    if (usageChanged) usageChanged();
    if (first && self.window.visible && !NSApp.hidden) [self animate:1];
    if (reusable) self.needsDisplay=qa || !suspended;
    else if (same) [self rankRows]; else [self query];
}
- (void)refreshMenu {
    if (qa || s.paused) return;
    [fleet scanLocal:NO];
    [self loadUsage:NO];
    if (!snapshot || llabs(time(NULL)-s.now)>=5) [self refreshLocal:NO];
}
- (void)refresh:(BOOL)force {
    if (qa || (s.paused && !force)) return;
    [fleet poll:force];
    [self requestAccount:force];
    [self refreshLocal:force];
}
- (void)refreshLocal:(BOOL)force {
    if (inFlight) {
        if (force) { queuedRefresh=YES; s.busy=1; self.needsDisplay=YES; }
        return;
    }
    inFlight=YES;
    if (force) {s.busy=1; self.needsDisplay=YES;}
    Reader *loader=reader;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        time_t now=time(NULL);
        Snapshot *data=[loader load:NSHomeDirectory() at:now force:force];
        deliver(^{
            self->inFlight=NO; self->s.busy=0;
            if (!self->s.paused || force || !self->snapshot) [self install:data at:now];
            if (self->queuedRefresh) {self->queuedRefresh=NO; [self refreshLocal:YES];}
        });
    }});
}
- (void)schedule {
    BOOL visible=!NSApp.hidden && self.window.visible && !self.window.miniaturized && (self.window.occlusionState & NSWindowOcclusionStateVisible);
    if (!qa && suspended!=(!visible)) {
        suspended=!visible;
        self.needsDisplay=visible;
    }
    if (!visible) { closeInsight(self); }
    if (!visible || s.paused || NSProcessInfo.processInfo.lowPowerModeEnabled) { [self stopMotion]; }
    I delay=dashboard_interval(&s,visible,NSProcessInfo.processInfo.lowPowerModeEnabled); checked();
    if (delay==timer.timeInterval) return;
    [timer invalidate]; timer=nil;
    if (delay && !qa) {
        __weak Board *weak=self;
        timer=[NSTimer scheduledTimerWithTimeInterval:delay repeats:YES block:^(NSTimer *t){(void)t; [weak refresh:NO];}];
        timer.tolerance=delay*.12;
        [self refresh:NO];
    }
}
- (void)chosen:(NSMenuItem *)item { [self act:item.tag value:[item.representedObject longLongValue]]; }
- (void)popup:(I)event {
    if (event==22 && (s.masked || !snapshot)) return;
    NSMenu *menu=[NSMenu new]; menu.autoenablesItems=NO;
    if (event==23) {
        [menu addItemWithTitle:@"Local sources · read only" action:nil keyEquivalent:@""];
        for (int i=1;i<=2;i++) {
            I n=i==1?s.hermes:s.codex;
            NSString *total=n<0?@"Unavailable":[NSString stringWithFormat:@"%lld sessions",n];
            [menu addItemWithTitle:[NSString stringWithFormat:@"%@    %@",sources()[i],total] action:nil keyEquivalent:@""];
        }
        if (s.warnings) [menu addItemWithTitle:@"One or more stores or metrics unavailable" action:nil keyEquivalent:@""];
        [menu addItemWithTitle:@"Only session metadata and usage counters shown" action:nil keyEquivalent:@""];
    } else {
        NSArray *names=event==20?states():event==21?sources():[@[@"All projects"] arrayByAddingObjectsFromArray:snapshot->projects];
        I active=event==20?s.status:event==21?s.source:s.project;
        const I *p=(const I *)totals.bytes+32+s.bots;
        for (int group=0;group<(event==22?2:1);group++) for (I i=0;i<(I)names.count;i++) {
            if (event==20 && s.tab==2 && (i==1 || i>4)) continue;
            NSString *title=names[i];
            if (event==22) {
                if (!i && group) continue;
                if (i && (!p[2*i-1] || (p[2*i-2]>0)!=(group==0))) continue;
                if (i) title=[title stringByAppendingFormat:@"    %@%lld",group?@"":@"●  ",p[2*i-1]];
            }
            NSMenuItem *item=[menu addItemWithTitle:title action:@selector(chosen:) keyEquivalent:@""];
            item.target=self; item.tag=event==20?7:event==21?9:8; item.representedObject=@(i);
            if (active==i) item.state=NSControlStateValueOn;
        }
    }
    NSPoint point=event==23?NSMakePoint(18,s.height-72):NSMakePoint(s.width-146-148*(event-20),s.tab==0?236:108);
    [menu popUpMenuPositioningItem:nil atLocation:point inView:self];
}
- (void)act:(I)event value:(I)value {
    closeInsight(self);qaInsight=nil;
    if (event>=70) { [fleet handle:event value:value anchor:anchor]; return; }
    if (event>=40) {
        if (qa) qaInsight=insightText(self,event,value);
        else showInsight(self,event,value,anchor);
        return;
    }
    if (event==30) {
        BOOL secret=(NSEvent.modifierFlags & NSEventModifierFlagOption)!=0 || (qa && value==1);
        [self details:secret?@"Hylium Nocturn  /  After hours":@"Hylium Nocturn" body:secret?@"programmed in BLOOD for speed\n\nSmall footprint. Fast decisions.\nBuilt for Apple Silicon.":@"A local workspace for your agents.\n\n⌘L   Working sessions\n⌘U   Costs and limits\n⌘⇧C   Agent hub\n⌘K   Privacy mode\n⌘R   Refresh now\n\n⌘,   Settings and appearance. Try the Option key on the mark." anchor:anchor];return;
    }
    if (event>=20) { [self popup:event]; return; }
    if (event==10) {
        if (value>=0 && s.selected<0) [self animate:10]; else [self stopMotion];
        s.selected=value; search.hidden=value>=0 || s.tab>=3; self.needsDisplay=YES; return;
    }
    I prior=s.tab;
    if (event==14 && s.billing==value) return;
    if (event==5 && value==3) s.billing=0;
    I result=dashboard_act(&s,event,value); checked();
    if (result==4) return;
    if (event==11 && !qa) [NSUserDefaults.standardUserDefaults setBool:s.masked forKey:@"HyliumPrivacy"];
    if (event==11 || event==12) [self stopMotion];
    else if (event==14) [self animate:14];
    else if (s.tab!=prior) [self animate:101+prior];
    else if (event<10) [self animate:1];
    if (event<=9 || event==14) [self requestAccount:NO];
    if (event==14) { self.needsDisplay=YES; return; }
    if (result==1) search.stringValue=@"";
    if (result==2) {[self refresh:YES]; return;}
    if (result==3) [self schedule];
    [self query];
}
- (BOOL)click:(NSPoint)point {
    [self displayIfNeeded];
    const Target *t=hits.bytes;
    for (NSInteger n=hits.length/sizeof(Target);n>0;n--) if (NSPointInRect(point,t[n-1].rect)) {
        Target hit=t[n-1];anchor=hit.rect;
        [self.window makeFirstResponder:self]; [self act:hit.event value:hit.value]; return YES;
    }
    return NO;
}
- (void)mouseDown:(NSEvent *)e { [self click:[self convertPoint:e.locationInWindow fromView:nil]]; }
@end
