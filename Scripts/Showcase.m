// Offscreen launch artwork. This entry point is never linked into the app.
#import "Board.h"
#import "Discovery.h"
#import "Fleet.h"
#import "Glance.h"
#import "Integrations.h"
#import "Providers.h"
#import "Usage.h"
#import "WatchTransport.h"

// Data.m couples these two empty value classes to the store reader. Use the
// same Data.h layout without linking the reader. Fail closed if an AppKit
// action ever tries to leave the in-memory snapshot, even in QA mode.
@implementation Metadata @end
@implementation Snapshot @end
static void __attribute__((noreturn)) unexpected(const char *name) {
    fprintf(stderr,"Showcase: unexpected live path: %s\n",name);
    exit(70);
}
@implementation Reader
- (Snapshot *)load:(NSString *)home at:(time_t)now force:(BOOL)force {
    (void)home; (void)now; (void)force; unexpected(__func__);
}
@end
NSData *readAccount(NSString *home,time_t now) { (void)home; (void)now; unexpected(__func__); }
NSData *readProviders(NSString *home,I now) { (void)home; (void)now; unexpected(__func__); }
NSData *readKeyUsage(NSString *home,I now) { (void)home; (void)now; unexpected(__func__); }
NSData *discoverAgents(NSString *home,int64_t now) { (void)home; (void)now; unexpected(__func__); }
BOOL fetchPlan(NSInteger provider,NSString *home,time_t now,int64_t out[6]) {
    (void)provider; (void)home; (void)now; (void)out; unexpected(__func__);
}
NSData *watchFetch(NSString *alias,NSString *path,NSString **issue) {
    (void)alias; (void)path; (void)issue; unexpected(__func__);
}
BOOL watchValidAlias(NSString *alias) { (void)alias; unexpected(__func__); }
const char *dashboard_label(const char *label) { (void)label; unexpected(__func__); }
NSString *providerName(I index) { (void)index; unexpected(__func__); }
void showIntegrations(Board *board) { (void)board; unexpected(__func__); }

static const I Now=1781800920; // June 18, 2026, 16:42 UTC
// Fleet.prepare asks each host for freshness against wall time. Keep the
// native policy but evaluate it against the same clock as the board.
@interface SampleHost : Remote @end
@implementation SampleHost
- (BOOL)fresh:(I)now { (void)now; return [super fresh:Now]; }
@end

static NSDictionary *agent(NSString *name,NSString *source,NSString *task,NSString *model,I state,I age,I tokens) {
    return @{@"name":name, @"source":source, @"task":task, @"model":model,
             @"state":@(state), @"updated":@(Now-age), @"started":@(Now-age-1800), @"tokens":@(tokens)};
}
static Remote *host(NSString *alias,NSArray *agents) {
    SampleHost *h=[SampleHost new];
    h->alias=alias; h->captured=Now; h->agents=agents;
    return h;
}
static void installHub(Fleet *fleet) {
    fleet->local=host(nil,@[
        agent(@"Skylark",@"crewai",@"Compare tide tables across six harbors",@"Lyra 4 Pro",1,4,86412),
        agent(@"Juniper",@"node",@"Wait for revised trail coordinates",@"Vela 3 Mini",2,178,12786),
        agent(@"Robin",@"python",@"Export sunrise calendars",@"Lyra 4 Pro",6,1740,185602)]);
    [fleet->hosts addObject:host(@"north-pier",@[
        agent(@"Beacon",@"langgraph",@"Route ferries around the east channel",@"Vela 3 Max",1,12,142760),
        agent(@"Harrier",@"autogen",@"Check the lighthouse photo index",@"Cirrus 2.5",4,732,48370)])];
    [fleet->hosts addObject:host(@"summit",@[
        agent(@"Kite",@"python",@"Build hillshade tiles for the ridge map",@"Cirrus 2.5",1,28,67234),
        agent(@"Oriole",@"custom",@"Review new waypoints",@"Vela 3 Mini",5,983,24640)])];
    [fleet prepare];
}

typedef struct {
    __unsafe_unretained NSString *name, *project, *model, *task;
    I evidence, age, elapsed, tokens;
} Session;
// Evidence values are the native Store.h codes. Blood classifies, ranks and
// totals these records; the screenshots never substitute display strings.
static const Session sessions[]={
    {@"Aster",  @"Meridian Atlas", @"Lyra 4 Pro",  @"Trace the coastline at high tide",           0,    3,  854, 186432},
    {@"Quill",  @"Meridian Atlas", @"Vela Code 3", @"Cache map tiles for offline routes",        11,   9,  382, 312840},
    {@"Finch",  @"Meridian Atlas", @"Cirrus 2.5",  @"Tune the dusk palette for low light",        0,   17, 227,  67482},
    {@"Lumen",  @"Wayglass",       @"Lyra 4 Pro",  @"Check keyboard navigation in the route planner",0,32, 1108, 115896},
    {@"Rook",   @"Windfall",       @"Vela 3 Max",  @"Wait for approval on the new trail legend",  4,  248,  972,  38560},
    {@"Sable",  @"Sundial",        @"Vela Code 3", @"Sync readings from the ridge stations",     11,  884, 1432,  94324},
    {@"Cove",   @"Wayglass",       @"Lyra 4 Pro",  @"Index seasonal trail closures",             2, 1342, 2200, 158612},
    {@"Wren",   @"Windfall",       @"Cirrus 2.5",  @"Publish the June field guide",               2, 2841, 1460,  72836},
    {@"Briar",  @"Sundial",        @"Vela 3 Mini", @"Refresh the station directory",              2, 3520,  784,  32446},
    {@"Kestrel",@"Meridian Atlas", @"Vela 3 Max",  @"Check island labels at each zoom level",     2, 5173,  937,  48616},
    {@"Osprey", @"Wayglass",       @"Vela Code 3", @"Build the route planner for tablets",       12, 7520,  826, 452836},
};

static Snapshot *sampleData(I *account) {
    Snapshot *d=[Snapshot new];
    d->bots=@[@"Aster",@"Briar",@"Cove",@"Finch",@"Kestrel",@"Lumen",@"Rook",@"Wren"];
    d->projects=@[@"Meridian Atlas",@"Sundial",@"Wayglass",@"Windfall"];
    d->midnight=Now-Now%86400;
    NSMutableArray *items=[NSMutableArray array];
    NSMutableDictionary *indices=[NSMutableDictionary dictionary];
    NSMutableData *records=[NSMutableData data], *meters=[NSMutableData data];
    // Recurring daily runs, scaled by day. The Codex activity chart is derived
    // from these same sessions, not an unrelated set of fabricated totals.
    const I volume[]={31,47,39,68,52,22,33,61,84,57,73,105,79,100};
    for (I day=13;day>=0;day--) {
        I first=items.count;
        for (size_t i=0;i<sizeof sessions/sizeof *sessions;i++) {
            Session job=sessions[i];
            BOOL codex=job.evidence>=10;
            I evidence=day==13 ? job.evidence : codex ? 12 : 2;
            I updated=Now-(13-day)*86400-job.age, turn=updated-job.elapsed;
            I tokens=job.tokens*volume[day]/100, output=tokens/(7+i%4);
            Metadata *m=[Metadata new];
            m->identity=[NSString stringWithFormat:@"%@-%lld",job.name,day];
            m->agent=job.name; m->task=job.task; m->project=job.project; m->model=job.model;
            dashboard_Record r={.source=codex?2:1, .evidence=evidence, .day=day,
                .project=1+[d->projects indexOfObject:job.project], .searched=1, .parent=-1,
                .started=turn-720, .updated=updated, .turn=turn, .tokens=tokens,
                .input=tokens-output, .output=output, .calls=4+tokens/5400};
            if (evidence!=0 && evidence!=11) r.ended=updated;
            if (codex) {
                d->codex++;
                r.item=2;
                account[DailyStart+day]+=tokens;
                if (day==13) {
                    account[26]+=r.input; account[27]+=r.input*3/5; account[28]+=output;
                }
            } else {
                d->hermes++;
                r.bot=1+[d->bots indexOfObject:job.name];
                if (!evidence) r.expires=updated+120;
                if (i==2) { r.parent=first; m->parentID=((Metadata *)items[first])->identity; }
                I cost=3*r.input+15*output;
                BOOL included=(day+i)%4==0;
                dashboard_Meter meter={.cache_read=r.input*2/3, .cache_write=r.input/9,
                    .reasoning=output/3, .estimate=cost, .actual=included?-1:cost*9/10, .included=included};
                r.meter=1+meters.length/sizeof meter;
                [meters appendBytes:&meter length:sizeof meter];
            }
            m->record=r;
            indices[m->identity]=@(items.count);
            [items addObject:m];
            [records appendBytes:&r length:sizeof r];
        }
    }
    d->items=items; d->indices=indices; d->records=records; d->meters=meters;
    account[29]=dashboard_price(account[26],account[27],account[28],2500000,250000,15000000);
    checked();
    return d;
}

static void populate(Board *board) {
    I a[AccountLength]={4200,Now-22,Now+8280, 6800,Now-22,Now+320400,
                        3100,Now-48,Now+12780, 5400,Now-48,Now+198000,
                        [30]=Now-5, [PlanStatus]=Reported, [PlanStatus+1]=Reported};
    [board install:sampleData(a) at:Now];
    board->account=[NSData dataWithBytes:a length:sizeof a];
    KeyUsage key={.captured=Now-80, .usage=32400000, .daily=2490000, .weekly=12980000,
                  .monthly=32400000, .limit=100000000, .remaining=67600000, .reset=3, .scanned=Now};
    board->keyUsage=[NSData dataWithBytes:&key length:sizeof key];
    const I deltas[]={240,380,210,520,720,630,440,310,150,270, 420,680,530,340,790,920,630,510,380,290,
                      180,110,250,480,340,560,750,620,430,570, 860,1050,910,690,510,190,270,410,590,460,
                      730,510,350,290,380,540,680,930,750,620, 490,330,470,710,850,640,780,980,840,610};
    _Static_assert(sizeof deltas==sizeof board->samples,"Live chart capacity changed");
    memcpy(board->samples,deltas,sizeof deltas);
    board->nSamples=sizeof deltas/sizeof *deltas;
    installHub(board->fleet);
}

// Never order a window or capture the desktop. Explicit pixels and logical
// size keep the bitmap at 2x regardless of the attached display's scale.
static NSWindow *offscreen(NSView *view) {
    NSRect frame=view.bounds;
    frame.origin=NSMakePoint(-20000,-20000);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed=NO;
    window.alphaValue=0;
    window.opaque=NO;
    window.backgroundColor=NSColor.clearColor;
    window.contentView=view;
    return window;
}
static BOOL save(NSView *view,NSString *dir,NSString *name) {
    @autoreleasepool {
        [view layoutSubtreeIfNeeded];
        NSSize size=view.bounds.size;
        NSBitmapImageRep *image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:size.width*2 pixelsHigh:size.height*2 bitsPerSample:8 samplesPerPixel:4
            hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        image.size=size;
        [view cacheDisplayInRect:view.bounds toBitmapImageRep:image];
        NSData *png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *file=[dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]];
        NSError *error=nil;
        if (png.length<2000 || ![png writeToFile:file options:NSDataWritingAtomic error:&error]) {
            fprintf(stderr,"%s: %s\n",file.fileSystemRepresentation,(error.localizedDescription ?: @"empty capture").UTF8String);
            return NO;
        }
        printf("%s  %ldx%ld\n",file.fileSystemRepresentation,(long)image.pixelsWide,(long)image.pixelsHigh);
        return YES;
    }
}
static BOOL render(NSString *dir) {
    NSError *error=nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
        fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);
        return NO;
    }
    Board *b=[[Board alloc] initWithFrame:NSMakeRect(0,0,1250,790)];
    b->qa=YES;
    populate(b);
    NSWindow *window=offscreen(b);
    if (!save(b,dir,@"Overview")) return NO;
    [b act:10 value:0];
    if (!save(b,dir,@"Detail")) return NO;
    [b act:1 value:3];
    if (!save(b,dir,@"Usage")) return NO;
    [b act:14 value:1];
    if (!save(b,dir,@"Costs")) return NO;
    [b act:1 value:4];
    if (!save(b,dir,@"AgentHub")) return NO;
    [b act:1 value:0];
    [b chooseTheme:1];
    if (!save(b,dir,@"Aurora")) return NO;
    [b chooseTheme:2];
    if (!save(b,dir,@"Nebula")) return NO;
    [window close];

    dashboard_StatusFacts facts;
    dashboard_facts(&b->s,b->snapshot->records.bytes,b->snapshot->items.count,&facts);
    checked();
    GlanceView *card=[GlanceView new];
    [card updateAccount:b->account key:b->keyUsage hermes:facts.hermes now:Now paused:NO];
    NSWindow *menu=offscreen(card);
    BOOL ok=save(card,dir,@"Glance");
    [menu close];
    return ok;
}
int main(int argc,const char *argv[]) {
    @autoreleasepool {
        if (argc<2) return 64;
        [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
        blood_thread_enter(); checked();
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSApp.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        [NSApp finishLaunching];
        BOOL ok=render(@(argv[1]));
        blood_thread_leave();
        return ok ? 0 : 1;
    }
}
