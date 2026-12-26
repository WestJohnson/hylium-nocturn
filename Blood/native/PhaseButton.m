#import "PhaseButton.h"
#import "Board.h"
#import "Orbit.h"

@implementation PhaseButton {
    NSTrackingArea *hoverArea;
    NSTimer *clock;
    BOOL hovered;
}
- (instancetype)initWithFrame:(NSRect)rect {
    if ((self=[super initWithFrame:rect])) {
        self.title=@"";self.bordered=NO;self.toolTip=@"Change background";
        self.accessibilityLabel=self.toolTip; self.wantsLayer=YES;
        _phase=1;
    }
    return self;
}
- (BOOL)isFlipped {return YES;}
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (hoverArea) [self removeTrackingArea:hoverArea];
    hoverArea=[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:hoverArea];
}
- (void)mouseEntered:(NSEvent *)e { (void)e; hovered=YES; [self pulse]; }
- (void)mouseExited:(NSEvent *)e { (void)e; hovered=NO; [self settle]; }
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (!window) {hovered=NO;[self settle];}
    [super viewWillMoveToWindow:window];
}
- (void)settle {
    [clock invalidate];clock=nil;_phase=1;self.needsDisplay=YES;
}
- (void)pulse {
    [self settle];
    Board *board=(Board *)self.superview;
    if (!board || board->qa ||
         board->s.paused || !self.window.visible || NSApp.hidden ||
        NSProcessInfo.processInfo.lowPowerModeEnabled || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;
    _phase=0;
    NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;
    __weak PhaseButton *weak=self;
    clock=[NSTimer scheduledTimerWithTimeInterval:1./60 repeats:YES block:^(NSTimer *timer){
        PhaseButton *button=weak;
        if (!button) { [timer invalidate]; return; }
        CGFloat p=(NSProcessInfo.processInfo.systemUptime-start)/.52;
        if (p>=1 || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) [button settle];
        else { button->_phase=p;button.needsDisplay=YES; }
    }];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    Board *board=(Board *)self.superview;
    if (board) drawOrbit(NSInsetRect(self.bounds,1,2),board->theme,_phase,hovered || self.highlighted);
}
@end