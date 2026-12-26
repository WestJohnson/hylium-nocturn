#import "Settings.h"
#import "Board.h"
#import "Backdrop.h"

@interface ThemeTile : NSButton
@end
@implementation ThemeTile
- (BOOL)isFlipped {return YES;}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSInteger choice=self.tag;
    BOOL chosen=self.state==NSControlStateValueOn;
    NSColor *tint=themeInk(choice,6);
    NSBezierPath *frame=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,2,2) xRadius:11 yRadius:11];
    [NSGraphicsContext saveGraphicsState]; [frame addClip];
    [themeInk(choice,0) setFill];NSRectFill(self.bounds);
    // Miniature dashboard, using the actual theme rather than asset thumbnails.
    NSAffineTransform *scale=[NSAffineTransform transform]; [scale scaleBy:0.10];[scale concat];
    if (choice==0) drawBackdrop(choice,NSMakeRect(0,66,1520,880));
    else drawBackdrop(choice,NSMakeRect(0,0,1240,940));
    [themeInk(choice,1) setFill];NSRectFill(NSMakeRect(0,0,248,940));
    [tint setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(86,112,76,76)] fill];
    for (int i=0;i<3;i++) { [themeInk(choice,5) setFill];NSRectFill(NSMakeRect(64,288+i*87,126,21)); }
    [themeInk(choice,4) setFill]; NSRectFill(NSMakeRect(326,142,336,36));
    for (int i=0;i<8;i++) {
        CGFloat h=(CGFloat[]){66,145,96,198,154,274,198,309}[i];
        [(i==7 ? themeInk(choice,7) : tint) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(330+i*94,582-h,66,h) xRadius:15 yRadius:15] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
    [chosen||self.highlighted?tint:themeInk(choice,3) setStroke];frame.lineWidth=chosen?2:1;[frame stroke];
    [self.title drawAtPoint:NSMakePoint(12,68) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],NSForegroundColorAttributeName:themeInk(choice,4)}];
    if (chosen) [@"✓" drawAtPoint:NSMakePoint(98,66) withAttributes:@{NSFontAttributeName:[NSFont boldSystemFontOfSize:15],NSForegroundColorAttributeName:tint}];
}
@end
@interface Preferences : NSView
@property(nonatomic,weak) Board *owner;
@end
@implementation Preferences
- (BOOL)isFlipped {return YES;}
- (void)drawRect:(NSRect)dirty {
    [themeInk(self.owner->theme,2) setFill];NSRectFill(dirty);
}
- (void)change:(NSButton *)sender {
    [self.owner chooseTheme:sender.tag];
    for (id tile in self.subviews) if ([tile isKindOfClass:ThemeTile.class]) [tile setState:tile==sender ? NSControlStateValueOn : NSControlStateValueOff];
    self.needsDisplay=YES;
}
@end
static void caption(NSView *view,NSString *label,CGFloat y,BOOL heading) {
    NSTextField *text=[NSTextField labelWithString:label];
    text.font=heading?([NSFont fontWithName:@"Baskerville-SemiBold" size:23] ?: [NSFont boldSystemFontOfSize:21]):[NSFont systemFontOfSize:13];
    text.textColor=heading?NSColor.labelColor:NSColor.secondaryLabelColor;
    text.frame=NSMakeRect(24,y,530,heading?30:20);[view addSubview:text];
}
NSPanel *settingsPanel(Board *board) {
    NSPanel *panel=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,574,276) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:YES];
    panel.title=@"Hylium Nocturn Settings";panel.releasedWhenClosed=NO;panel.floatingPanel=NO;
    Preferences *view=[[Preferences alloc] initWithFrame:panel.contentView.bounds];view.owner=board;panel.contentView=view;
    caption(view,@"Appearance",18,YES);
    for (NSInteger i=0;i<4;i++) {
        ThemeTile *tile=[[ThemeTile alloc] initWithFrame:NSMakeRect(22+135*i,55,124,94)];
        tile.title=themeName(i);tile.target=view;tile.action=@selector(change:);tile.tag=i;
        tile.bordered=NO;tile.focusRingType=NSFocusRingTypeExterior;
        [tile setButtonType:NSButtonTypeRadio];tile.state=i==board->theme?NSControlStateValueOn:NSControlStateValueOff;
        tile.accessibilityLabel=[themeName(i) stringByAppendingString:@" appearance"];[view addSubview:tile];
    }
    caption(view,@"Usage sources",169,YES);
    caption(view,board->onlinePlans?@"Plan limits come from your signed-in Codex and Claude Code clients.":@"Local-only mode is active. Online plan checks are off.",207,NO);
    caption(view,@"Daily totals use local Codex usage events. No model prompts are sent.",230,NO);
    [panel center]; return panel;
}