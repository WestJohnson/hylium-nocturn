#import <AppKit/AppKit.h>
@interface PhaseButton : NSButton
@property(nonatomic,readonly) CGFloat phase;
- (void)pulse;
- (void)settle;
@end
