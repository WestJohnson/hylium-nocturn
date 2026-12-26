#import <AppKit/AppKit.h>
#import "Data.h"
@class Fleet;

typedef struct { NSRect rect; I event, value; } Target;
@interface Board : NSView <NSSearchFieldDelegate> {
@public dashboard_State s;
    Snapshot *snapshot;
    NSSearchField *search;
    NSMutableData *hits, *totals, *entries, *searched;
    I count, samples[60], nSamples;
    NSMutableArray *tips;
    NSTimer *timer;
    Reader *reader;
    NSData *account, *providers, *keyUsage;
    void (^usageChanged)(void);
    void (^hubChanged)(void);
    BOOL onlinePlans;
    Fleet *fleet;
    NSInteger theme;
    NSPopover *info;
    NSString *qaInsight;
    NSRect anchor;
    NSRect clip;
    BOOL inFlight, qa;
    I reads;
}
- (void)details:(NSString *)title body:(NSString *)body anchor:(NSRect)rect;
- (void)loadUsage:(BOOL)force;
- (void)refreshMenu;
- (void)chooseTheme:(NSInteger)index;
- (void)install:(Snapshot *)data at:(time_t)now;
- (void)query;
- (void)refresh:(BOOL)force;
- (void)schedule;
- (void)act:(I)event value:(I)value;
- (BOOL)click:(NSPoint)point;
- (void)move:(I)amount rail:(BOOL)rail;
@end
NSData *readAccount(NSString *home,time_t now);
NSData *readWithPlans(NSString *home,time_t now);
void paint(Board *board);
NSColor *ink(I color);
NSString *displayCount(I value);
void checked(void);