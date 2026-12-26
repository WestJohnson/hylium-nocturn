// Compile against the actual delegate and its native/Blood bindings. No live menu,
// keyboard events, desktop activation, network transport or writes to user defaults.
#define main app_entry
#import "main.m"
#undef main
#ifdef GLANCE_BENCH
#import <libproc.h>
#endif
#import <mach/mach_time.h>
#include <assert.h>
static double us(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000.; }
static int cmp(const void *a,const void *b) {double x=*(double*)a,y=*(double*)b;return (x>y)-(x<y);}
static void measure(const char *what,int n,void (^task)(void)) {
    double v[250];assert(n<=250);
    for (int i=-3;i<n;i++) { @autoreleasepool {
        double t=us();task();if(i>=0) v[i]=us()-t;
    }}
    qsort(v,n,sizeof(double),cmp);
    printf("%s n=%d min=%.3f median=%.3f p95=%.3f max=%.3f us\n",what,n,v[0],v[n/2],v[(95*n+99)/100-1],v[n-1]);
}
#ifdef GLANCE_BENCH
static void footprint(int count) {
    struct rusage_info_v4 usage={0};
    int code=proc_pid_rusage(getpid(),RUSAGE_INFO_V4,(rusage_info_t *)&usage);
    assert(code==0);
    printf("afterOpens=%d footprint=%.3f MiB\n",count,usage.ri_phys_footprint/1048576.);
}
// Time receipt by the actual open-menu observer. No UI display, account API
// call, desktop event or SSH transport. Keep the board and menu alive.
static void tracking(Delegate *owner,Board *b) {
    NSMenu *menu=[NSMenu new];
    b->qa=NO;
    __block int callbacks=0;
    void (^load)(void)=^{
        b->account=nil;b->keyUsage=nil;
        [owner menuNeedsUpdate:menu];[owner menuWillOpen:menu];
        void (^notify)(void)=b->usageChanged;
        __block BOOL done=NO;
        __weak Board *weak=b;
        b->usageChanged=^{
            notify(); Board *current=weak;
            if (current && current->account) { callbacks++;done=YES;CFRunLoopStop(CFRunLoopGetMain()); }
        };
        CFRunLoopRunInMode((__bridge CFStringRef)NSEventTrackingRunLoopMode,45,NO);
        assert(done && b->account.length>=31*sizeof(I) && b->keyUsage.length==sizeof(KeyUsage));
        [owner menuDidClose:menu];assert(!b->usageChanged);
    };
    double initial=us();load();printf("firstReceipt=%.3f us\n",us()-initial);
    measure("asyncReceipt",31,load);
    assert(callbacks==35 && !b->timer && !b->providers);
    NSData *cached=b->account;
    footprint(0);
    for (int i=1;i<=1000;i++) {
        @autoreleasepool {
            [owner menuNeedsUpdate:menu]; [owner menuWillOpen:menu]; [owner menuDidClose:menu];
            assert(!b->usageChanged && !b->timer && b->account==cached);
        }
        if (i==100 || i==500 || i==1000) footprint(i);
    }
}
#endif
int main(int argc, const char **argv) { @autoreleasepool {
    (void)argc;(void)argv;
    blood_thread_enter();checked(); [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];[NSApp finishLaunching];
    Board *b=[[Board alloc] initWithFrame:NSMakeRect(0,0,1250,790)];b->qa=YES;b->s.masked=1;
    Delegate *owner=[Delegate new];[owner setValue:b forKey:@"board"];
    NSString *home=NSHomeDirectory();time_t now=time(NULL);
    Snapshot *d=[b->reader load:home at:now force:YES];assert(d->items.count);
    [b install:d at:now];
#ifdef GLANCE_BENCH
    if (argc==2 && !strcmp(argv[1],"--tracking")) { tracking(owner,b);blood_thread_leave();return 0; }
#endif
    b->account=readAccount(home,now);
#ifdef GLANCE_BENCH
    b->keyUsage=readKeyUsage(home,now);
#endif
    NSMenu *menu=[NSMenu new];
    printf("rows=%lu\n",(unsigned long)d->items.count);
    double first=us();[owner menuNeedsUpdate:menu];printf("firstMenu=%.3f us\n",us()-first);
    assert(menu.numberOfItems>=9);
    measure("menu",201,^{[owner menuNeedsUpdate:menu];});
    measure("rank",201,^{[b query];});
    measure("refresh",51,^{Snapshot *s=[b->reader load:home at:now force:NO];[b install:s at:now];});
    measure("usageIO",21,^{assert(readAccount(home,now).length>=31*sizeof(I));});
    NSWindow *win=[[NSWindow alloc] initWithContentRect:b.bounds styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed=NO;win.alphaValue=0;[win setFrameOrigin:NSMakePoint(-20000,-20000)];win.contentView=b;[win orderBack:nil];
    NSBitmapImageRep *bitmap=[b bitmapImageRepForCachingDisplayInRect:b.bounds];
    printf("overviewPixels=%ldx%ld\n",bitmap.pixelsWide,bitmap.pixelsHigh);
    measure("overview",31,^{[b cacheDisplayInRect:b.bounds toBitmapImageRep:bitmap];});
#ifdef GLANCE_BENCH
    measure("keyIO",51,^{assert(readKeyUsage(home,now).length==sizeof(KeyUsage));});
#endif
    for (NSMenuItem *item in menu.itemArray) if (item.view) {
        NSView *card=item.view;item.view=nil; [b addSubview:card];
        NSBitmapImageRep *small=[card bitmapImageRepForCachingDisplayInRect:card.bounds];
        printf("cardPixels=%ldx%ld\n",small.pixelsWide,small.pixelsHigh);
        measure("card",101,^{[card cacheDisplayInRect:card.bounds toBitmapImageRep:small];});
        [card removeFromSuperview];break;
    }
    [win orderOut:nil];[win close];blood_thread_leave();return 0;
} }