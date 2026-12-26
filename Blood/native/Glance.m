#import "Glance.h"
#import "Backdrop.h"
#import "Providers.h"

// The same five bands drive drawing, hit testing and VoiceOver, even while loading.
typedef NS_ENUM(NSInteger, Band) { Outside = -1, Today, Codex, Claude, Hermes, Router, BandCount };
static const NSInteger tags[] = {3, 3, 3, 7, 6};
static NSRect bandRect(Band band) {
    static const CGFloat edge[] = {4, 84, 152, 196, 234, 276};
    return NSMakeRect(6, edge[band], 332, edge[band+1] - edge[band]);
}
static Band bandAt(NSPoint point) {
    for (Band i = Today; i < BandCount; i++) if (NSPointInRect(point, bandRect(i))) return i;
    return Outside;
}

typedef NS_ENUM(int, Reading) { Loading, Missing, Stale, Fresh, Fetching, NotConnected, NotReported };
typedef struct { Reading state; int64_t basis, captured, reset; } Gauge;
static NSString *status(Reading state) {
    switch (state) {
        case Loading: return @"Loading…";
        case Missing: return @"Unavailable";
        case Stale: return @"Stale";
        case Fresh: return @"";
        case Fetching: return @"Fetching…";
        case NotConnected: return @"Not connected";
        case NotReported: return @"Not reported";
    }
}
// The 31-word prefix is stable. Newer readers append independent optional words.
static int64_t accountWord(NSData *account, NSUInteger index) {
    int64_t value = 0;
    if (index < account.length / sizeof value)
        [account getBytes:&value range:NSMakeRange(index * sizeof value, sizeof value)];
    return value;
}
static BOOL recent(int64_t stamp, int64_t now, int64_t age) {
    return stamp > 0 && stamp <= now && now - stamp <= age;
}
static NSString *clockTime(int64_t stamp) {
    NSDateComponents *c = [NSCalendar.currentCalendar components:NSCalendarUnitHour | NSCalendarUnitMinute
                                                       fromDate:[NSDate dateWithTimeIntervalSince1970:stamp]];
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)c.hour, (long)c.minute];
}
static NSString *duration(int64_t seconds) {
    if (seconds <= 0) return @"—";
    if (seconds < 60) return @"<1m";
    if (seconds < 3600) return [NSString stringWithFormat:@"%lldm", seconds/60];
    if (seconds < 86400) return [NSString stringWithFormat:@"%lldh %lldm", seconds/3600, seconds/60%60];
    if (seconds/86400 > 99) return @">99d";
    return [NSString stringWithFormat:@"%lldd %lldh", seconds/86400, seconds/3600%24];
}
static NSString *percent(int64_t basis) {
    if (basis > 0 && basis < 10) return @"<0.1%";
    if (basis<1000 && basis%100) return [NSString stringWithFormat:@"%.1f%%",basis/100.];
    if (basis > 9900 && basis < 10000) return @">99%";
    return [NSString stringWithFormat:@"%lld%%", (basis+50)/100];
}
static NSString *compact(int64_t n) {
    if (n < 0) return @"—";
    if (n < 10000) return [NSString stringWithFormat:@"%lld", n];
    static NSString *const units[] = {@"", @"K", @"M", @"B", @"T", @"Qa", @"Qi"};
    double value = n;
    int unit = 0;
    while (value >= 999.5) { value /= 1000; unit++; }
    return [NSString stringWithFormat:@"%.*f%@", value < 10 ? 2 : value < 100 ? 1 : 0, value, units[unit]];
}
static NSString *money(int64_t micro) {
    if (micro < 0) return @"—";
    if (micro > 0 && micro < 10000) return @"<$0.01";
    if (micro >= 10000000000LL) return [@"$" stringByAppendingString:compact(micro/1000000)];
    return [NSString stringWithFormat:@"$%.2f", micro/1000000.0];
}
static NSString *describe(Gauge g) {
    if (g.state != Fresh) return status(g.state);
    NSString *reset = g.reset > 0 ? [@"resets in " stringByAppendingString:duration(g.reset)] : @"reset unknown";
    return [NSString stringWithFormat:@"%@ used at %@, %@", percent(g.basis), clockTime(g.captured), reset];
}

// Canvas slots shared with the dashboard. The menu never inherits system vibrancy.
typedef NS_ENUM(int, Ink) { Surface = 0, Panel = 2, Line, Text, Muted, Accent, Mint, Warning,
                            Mauve = 10, Highlight, Track, Chart };
typedef NS_ENUM(int, Face) { Headline, Provider, Metric, Value, Detail, Caption, Column, FaceCount };
static const CGFloat firstX = 108, secondX = 214, gaugeWidth = 95;

// Only cache type, never the strings from an account snapshot.
static NSDictionary *style(NSInteger theme, Face face, Ink ink) {
    static NSDictionary *styles[4][FaceCount][Chart+1];
    NSDictionary *attributes = styles[theme][face][ink];
    if (!attributes) {
        static const CGFloat sizes[] = {16, 13.5, 26, 13, 12, 11, 11};
        CGFloat size = sizes[face];
        NSFontWeight weight = face == Caption ? NSFontWeightRegular : face == Detail ? NSFontWeightMedium : NSFontWeightSemibold;
        NSFont *font = [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
        if (theme == 0 && (face == Headline || face == Provider)) {
            NSFontDescriptor *serif = [font.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignSerif];
            if (serif) font = [NSFont fontWithDescriptor:serif size:size] ?: font;
        }
        attributes = @{NSFontAttributeName:font, NSForegroundColorAttributeName:themeInk(theme, ink)};
        styles[theme][face][ink] = attributes;
    }
    return attributes;
}
// A negative x anchors the right edge. Return the end of the run for inline units.
static CGFloat label(NSInteger theme, NSString *text, CGFloat x, CGFloat y, Face face, Ink ink) {
    NSDictionary *attributes = style(theme, face, ink);
    NSSize extent = [text sizeWithAttributes:attributes];
    if (x < 0) x = -x - ceil(extent.width);
    [text drawAtPoint:NSMakePoint(x, round(y-extent.height/2)) withAttributes:attributes];
    return x + ceil(extent.width);
}
static void fill(NSRect rect, CGFloat radius, NSColor *color) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}
static void drawGauge(NSInteger theme, Gauge g, CGFloat x, CGFloat y, Ink accent, BOOL sharedStatus) {
    if (g.state != Fresh) {
        label(theme, @"—", x, y+6, Value, Muted);
        if (!sharedStatus) label(theme, status(g.state), -(x+gaugeWidth), y+6, Caption, g.state == Stale ? Mauve : Muted);
        return;
    }
    CGFloat end = label(theme, percent(g.basis), x, y, Value, Text);
    NSString *remaining = duration(g.reset);
    NSString *reset = [@"↻ " stringByAppendingString:remaining];
    // At 100% with a two-digit hour and minute, drop the icon, not a digit.
    if (end + 5 + ceil([reset sizeWithAttributes:style(theme, Caption, Muted)].width) > x+gaugeWidth)
        reset = remaining;
    label(theme, reset, -(x+gaugeWidth), y, Caption, Muted);
    NSRect bar = NSMakeRect(x, y+11, gaugeWidth, 6);
    CGFloat radius = theme == 0 ? 1.5 : 3;
    fill(bar, radius, themeInk(theme, Track));
    if (g.basis > 0) {
        bar.size.width = MAX(1, gaugeWidth*g.basis/10000.0);
        fill(bar, radius, themeInk(theme, accent));
    }
}

// A shallow garnet wash ends at the first rule. Paired cuts echo the winged H
// without putting texture behind the readings or rasterizing the card.
static void drawNocturneHeader(NSBezierPath *card) {
    static NSGradient *wash;
    if (!wash) wash = [[NSGradient alloc] initWithColors:@[themeInk(0, Highlight), themeInk(0, Panel), themeInk(0, Surface)]];
    [NSGraphicsContext saveGraphicsState];
    [card addClip];
    [wash drawFromPoint:NSMakePoint(0, 4) toPoint:NSMakePoint(0, 84) options:0];
    [NSGraphicsContext restoreGraphicsState];
}
static void drawEngraving(void) {
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, 172, 84.5);
    CGContextSetFillColorWithColor(c, themeInk(0, Accent).CGColor);
    for (int side = 0; side < 2; side++) {
        CGContextSetAlpha(c, .62);
        CGContextMoveToPoint(c, 3, -1);
        CGContextAddLineToPoint(c, 33, 0);
        CGContextAddLineToPoint(c, 10, 1);
        CGContextAddLineToPoint(c, 5, 3.5);
        CGContextFillPath(c);
        CGContextScaleCTM(c, -1, 1);
    }
    CGContextSetAlpha(c, 1);
    CGContextMoveToPoint(c, 0, -4.5);
    CGContextAddLineToPoint(c, 1.8, 0);
    CGContextAddLineToPoint(c, 0, 5.5);
    CGContextAddLineToPoint(c, -1.8, 0);
    CGContextFillPath(c);
    CGContextRestoreGState(c);
}

@interface GlanceView ()
- (BOOL)openBand:(Band)band;
@end
@interface GlanceAction : NSAccessibilityElement
@property Band band;
@end
@implementation GlanceAction
- (BOOL)accessibilityPerformPress { return [(GlanceView *)self.accessibilityParent openBand:self.band]; }
@end

@implementation GlanceView {
    NSArray<GlanceAction *> *_actions;
    Band _hover;
    BOOL _paused, _partial;
    Gauge _gauges[4];
    Reading _daily, _sync;
    NSString *_providerStatus[2];
    int64_t _days[14], _estimate, _scan, _hermes;
    KeyUsage _key;
}
+ (NSSize)preferredSize { return NSMakeSize(344, 280); }
- (NSSize)intrinsicContentSize { return GlanceView.preferredSize; }
- (BOOL)isFlipped { return YES; }
- (instancetype)init { return [self initWithFrame:NSZeroRect]; }
- (instancetype)initWithFrame:(NSRect)frame {
    frame.size = GlanceView.preferredSize;
    if ((self = [super initWithFrame:frame])) {
        _hover = Outside;
        self.accessibilityElement = YES;
        self.accessibilityRole = NSAccessibilityGroupRole;
        NSMutableArray *actions = [NSMutableArray array];
        for (Band i = Today; i < BandCount; i++) {
            GlanceAction *action = [GlanceAction new];
            action.band = i;
            action.accessibilityParent = self;
            action.accessibilityRole = NSAccessibilityButtonRole;
            // AX coordinates rise from the bottom, including for a flipped NSView.
            NSRect rect = bandRect(i);
            rect.origin.y = NSHeight(self.bounds) - NSMaxY(rect);
            action.accessibilityFrameInParentSpace = rect;
            action.accessibilityHelp = i == Router ? @"Open Providers" : i == Hermes ? @"Open Activity" : @"Open Costs & Limits";
            [actions addObject:action];
        }
        _actions = actions;
        NSTrackingAreaOptions options = NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways |
                                        NSTrackingInVisibleRect | NSTrackingEnabledDuringMouseDrag;
        [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:options owner:self userInfo:nil]];
        [self updateAccount:nil key:nil hermes:-1 now:0 paused:NO];
    }
    return self;
}
- (NSArray *)accessibilityChildren { return _actions; }
- (NSInteger)tagAtPoint:(NSPoint)point {
    Band band = bandAt(point);
    return band == Outside ? -1 : tags[band];
}
- (BOOL)openBand:(Band)band {
    void (^route)(NSInteger) = self.route;
    if (band == Outside || !route) return NO;
    [self setHover:Outside];
    [self.enclosingMenuItem.menu cancelTracking];
    route(tags[band]);
    return YES;
}
- (void)setTheme:(NSInteger)theme {
    if (theme < 0 || theme > 3) theme = 0;
    if (_theme == theme) return;
    _theme = theme;
    self.needsDisplay = YES;
}
- (void)setHover:(Band)band {
    if (_hover == band) return;
    if (_hover != Outside) [self setNeedsDisplayInRect:bandRect(_hover)];
    _hover = band;
    if (_hover != Outside) [self setNeedsDisplayInRect:bandRect(_hover)];
}
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self setHover:Outside]; }
- (void)mouseMoved:(NSEvent *)event { [self setHover:bandAt([self convertPoint:event.locationInWindow fromView:nil])]; }
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseExited:(NSEvent *)event { (void)event; [self setHover:Outside]; }
- (void)mouseDragged:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseDown:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseUp:(NSEvent *)event { [self openBand:bandAt([self convertPoint:event.locationInWindow fromView:nil])]; }

- (void)updateAccount:(NSData *)account key:(NSData *)key hermes:(int64_t)tokens now:(int64_t)now paused:(BOOL)paused {
    _paused = paused;
    // Before the first load, a paused monitor has no outstanding read.
    if (paused && !account) account=NSData.data;
    if (paused && !key) key=NSData.data;
    _hermes = tokens;
    // Copy only whole snapshots. Never retain a mutable or potentially unaligned byte buffer.
    int64_t a[31];
    BOOL complete = account.length >= sizeof a;
    if (complete) [account getBytes:a length:sizeof a];
    _partial = accountWord(account, 31) != 0;
    for (int i = 0; i < 4; i++) {
        Gauge g = {.state = account ? Missing : Loading};
        if (complete && a[3*i] >= 0 && a[3*i] <= 10000 && a[3*i+1] > 0) {
            int64_t captured = a[3*i+1], reset = a[3*i+2];
            if (!recent(captured, now, 1800) || (reset > 0 && reset <= now)) g.state = Stale;
            else g = (Gauge){Fresh, a[3*i], captured, reset > now ? reset-now : 0};
        }
        _gauges[i] = g;
    }
    // Connection state is independent of the most recent usable measurement.
    // Only a current response with a sibling reading establishes a missing window.
    for (int i = 0; i < 2; i++) {
        int64_t hint = accountWord(account, 32+i);
        _providerStatus[i] = hint == 1 && !paused ? status(Fetching) : hint == 2 ? status(NotConnected) : nil;
        if (hint != 3) continue;
        Gauge *pair = &_gauges[2*i];
        if (pair[0].state == Missing && pair[1].state == Fresh) pair[0].state = NotReported;
        if (pair[1].state == Missing && pair[0].state == Fresh) pair[1].state = NotReported;
    }
    _daily = account ? Missing : Loading;
    if (complete && a[30] > 0) {
        _daily = Stale;
        if (recent(a[30], now, 3600) && [NSCalendar.currentCalendar isDate:[NSDate dateWithTimeIntervalSince1970:a[30]]
                                                          inSameDayAsDate:[NSDate dateWithTimeIntervalSince1970:now]]) {
            memcpy(_days, a+12, sizeof _days);
            _estimate = a[29];
            _scan = a[30];
            _daily = _days[13] >= 0 || _estimate >= 0 ? Fresh : Missing;
        }
    }
    _sync = key ? Missing : Loading;
    _key = (KeyUsage){0};
    if (key.length == sizeof _key) {
        [key getBytes:&_key length:sizeof _key];
        if (_key.invalid) _sync = Stale;
        else if (!_key.captured) _sync = Missing;
        else _sync = recent(_key.captured, now, 3600) ? Fresh : Stale;
    }
    [self updateLabels];
    self.needsDisplay = YES;
}
- (NSString *)dailyStatus {
    if (!_partial) return status(_daily);
    return _daily == Stale ? @"Partial scan · Stale" : @"Partial scan · totals unavailable";
}
- (void)updateLabels {
    self.accessibilityLabel = _paused ? @"Usage, monitoring paused" : @"Usage";
    NSString *daily = [self dailyStatus];
    if (_daily == Fresh) {
        if (!_partial) {
            NSString *count = _days[13] < 0 ? @"unavailable" : @(_days[13]).stringValue;
            daily = [NSString stringWithFormat:@"%@ tokens, standard API estimate %@", count, money(_estimate)];
        }
        daily = [daily stringByAppendingFormat:@", scanned at %@", clockTime(_scan)];
    }
    _actions[Today].accessibilityLabel = [@"Codex today, " stringByAppendingString:daily];
    for (int i = 0; i < 2; i++) {
        NSString *name = i == 0 ? @"Codex" : @"Claude";
        if (_providerStatus[i] && _gauges[2*i].state == Missing && _gauges[2*i+1].state == Missing) {
            _actions[Codex+i].accessibilityLabel = [NSString stringWithFormat:@"%@, 5 hours and weekly %@", name, _providerStatus[i]];
            continue;
        }
        if (_providerStatus[i]) name = [name stringByAppendingFormat:@", %@", _providerStatus[i]];
        _actions[Codex+i].accessibilityLabel = [NSString stringWithFormat:@"%@, 5 hours %@, weekly %@", name,
                                               describe(_gauges[2*i]), describe(_gauges[2*i+1])];
    }
    _actions[Hermes].accessibilityLabel = [NSString stringWithFormat:@"Hermes, all-time local tokens, %@", _hermes < 0 ? @"unavailable" : @(_hermes).stringValue];
    NSString *sync = _sync == Fresh ? [NSString stringWithFormat:@"%@ this month, %@ remaining, synced at %@", money(_key.monthly), money(_key.remaining), clockTime(_key.captured)] : status(_sync);
    if (_sync==Missing) sync=@"Set up tracking";
    _actions[Router].accessibilityLabel = [@"OpenRouter, " stringByAppendingString:sync];
}
- (void)drawToday {
    CGFloat end = label(_theme, @"Codex today", 20, 21, Headline, Text);
    if (_daily == Fresh) label(_theme, clockTime(_scan), end+8, 21, Caption, Muted);
    if (_paused) label(_theme, @"Ⅱ Paused", _daily == Fresh ? -209 : end+8, 21, Caption, Warning);
    BOOL usable = _daily == Fresh && !_partial;
    CGFloat right = label(_theme, usable ? compact(_days[13]) : @"—", 20, 47, Metric, Text);
    label(_theme, @"tokens", right+6, 51, Detail, Muted);
    if (!usable) {
        label(_theme, [self dailyStatus], 20, 69, Detail, _daily == Stale ? Mauve : _partial ? Warning : Muted);
        return;
    }
    NSString *estimate = _estimate < 0 ? @"API estimate unavailable" : [NSString stringWithFormat:@"≈ %@ at API rates", money(_estimate)];
    label(_theme, estimate, 20, 69, Detail, Accent);
    int64_t peak = 0;
    for (int i = 0; i < 14; i++) peak = MAX(peak, _days[i]);
    if (!peak) return;
    for (int i = 0; i < 14; i++) {
        if (_days[i] < 0) continue;
        CGFloat h = _days[i] == 0 ? 1 : MAX(2, round(36.0*_days[i]/peak));
        CGFloat x = secondX+7*i;
        Ink ink = i == 13 ? (_theme == 0 ? Text : Accent) : Chart;
        if (_theme != 0 || h < 4) {
            fill(NSMakeRect(x, 56-h, 5, h), _theme == 0 ? 0 : 2, themeInk(_theme, ink));
        } else {
            // Each lancet's tip is the actual data height.
            NSPoint points[] = {{x,56}, {x,58-h}, {x+2.5,56-h}, {x+5,58-h}, {x+5,56}};
            CGContextRef c = NSGraphicsContext.currentContext.CGContext;
            CGContextSetFillColorWithColor(c, themeInk(_theme, ink).CGColor);
            CGContextAddLines(c, points, 5);
            CGContextFillPath(c);
        }
    }
    label(_theme, @"Last 14 days", -296, 69, Caption, Muted);
}
- (void)drawLimits:(NSString *)name first:(int)i center:(CGFloat)y accent:(Ink)accent {
    Gauge a = _gauges[i], b = _gauges[i+1];
    NSString *connection = _providerStatus[i/2];
    BOOL shared = a.state == b.state && a.state != Fresh && (!connection || a.state == Missing);
    // Show the older of two fresh capture times, never a newer timestamp for older data.
    int64_t stamp = a.captured && b.captured ? MIN(a.captured, b.captured) : MAX(a.captured, b.captured);
    NSString *caption = connection ?: (stamp ? clockTime(stamp) : shared ? status(a.state) : @"—");
    label(_theme, name, 20, y, Provider, Text);
    label(_theme, caption, 20, y+16, Caption, shared && a.state == Stale ? Mauve : Muted);
    drawGauge(_theme, a, firstX, y, accent, shared);
    drawGauge(_theme, b, secondX, y, accent, shared);
}
- (void)drawRouter {
    label(_theme, @"OpenRouter", 20, _sync == Fresh ? 247 : 254, Provider, Text);
    if (_sync == Fresh) {
        label(_theme, clockTime(_key.captured), 20, 263, Caption, Muted);
        label(_theme, @"This month", firstX, 247, Caption, Muted);
        label(_theme, @"Remaining", secondX, 247, Caption, Muted);
        label(_theme, money(_key.monthly), firstX, 263, Value, Text);
        label(_theme, money(_key.remaining), secondX, 263, Value, Text);
    } else {
        NSString *message = _sync == Missing ? @"Set up tracking" : _sync == Stale ? @"Stale · Refresh snapshot" : status(_sync);
        label(_theme, message, -309, 254, Detail, _sync == Stale ? Mauve : Accent);
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect bounds = NSInsetRect(self.bounds, 6, 4);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:10 yRadius:10];
    [themeInk(_theme, Surface) setFill];
    [card fill];
    if (_theme == 0 && NSMinY(dirtyRect) < 84) drawNocturneHeader(card);
    if (_hover != Outside) fill(NSInsetRect(bandRect(_hover), 3, 1), 7, themeInk(_theme, Highlight));
    [themeInk(_theme, Line) setStroke];
    [card stroke];
    [themeInk(_theme, Line) setFill];
    NSRectFill(NSMakeRect(20, 84, 304, 1));
    NSRectFill(NSMakeRect(20, 196, 304, 1));
    NSRectFill(NSMakeRect(20, 234, 304, 1));
    if (_theme == 0 && NSMinY(dirtyRect) < 90) drawEngraving();
    if (NSIntersectsRect(dirtyRect, bandRect(Today))) [self drawToday];
    if (NSIntersectsRect(dirtyRect, bandRect(Codex))) {
        label(_theme, @"Limits", 20, 100, Column, Muted);
        label(_theme, @"5h used", firstX, 100, Column, Muted);
        label(_theme, @"Weekly used", secondX, 100, Column, Muted);
        [self drawLimits:@"Codex" first:0 center:122 accent:Chart];
    }
    if (NSIntersectsRect(dirtyRect, bandRect(Claude))) [self drawLimits:@"Claude" first:2 center:165 accent:Mint];
    if (NSIntersectsRect(dirtyRect, bandRect(Hermes))) {
        label(_theme, @"Hermes", 20, 215, Provider, Text);
        label(_theme, @"Local · all time", firstX, 215, Caption, Muted);
        label(_theme, [compact(_hermes) stringByAppendingString:@" tokens"], -309, 215, Detail, Text);
    }
    if (NSIntersectsRect(dirtyRect, bandRect(Router))) [self drawRouter];
    for (Band i = Today; i < BandCount; i++) {
        if (!NSIntersectsRect(dirtyRect, bandRect(i))) continue;
        CGFloat y = i == Codex ? 130 : NSMidY(bandRect(i));
        NSBezierPath *arrow = [NSBezierPath bezierPath];
        [arrow moveToPoint:NSMakePoint(320, y-3.5)];
        [arrow lineToPoint:NSMakePoint(323.5, y)];
        [arrow lineToPoint:NSMakePoint(320, y+3.5)];
        arrow.lineWidth = 1.5;
        arrow.lineJoinStyle = NSLineJoinStyleRound;
        arrow.lineCapStyle = NSLineCapStyleRound;
        [themeInk(_theme, _hover == i ? Accent : Muted) setStroke];
        [arrow stroke];
    }
}
@end