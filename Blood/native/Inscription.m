#import "Inscription.h"

// Lettering master in points. Hold the main stems on whole pixels at 1×;
// reserve the half-tones for the cut shoulders, pen turns and pointed feet.
static CGPathRef newInscription(void) {
    CGMutablePathRef path=CGPathCreateMutable();
    __block CGFloat x=0;
    void (^move)(CGFloat,CGFloat)=^(CGFloat a,CGFloat b) { CGPathMoveToPoint(path,NULL,x+a,b); };
    void (^line)(CGFloat,CGFloat)=^(CGFloat a,CGFloat b) { CGPathAddLineToPoint(path,NULL,x+a,b); };
    void (^turn)(CGFloat,CGFloat,CGFloat,CGFloat)=^(CGFloat a,CGFloat b,CGFloat c,CGFloat d) {
        CGPathAddQuadCurveToPoint(path,NULL,x+a,b,x+c,d);
    };

    for (const char *s="written in blood"; *s; s++) {
        switch (*s) {
            case ' ': x+=3; continue;
            case 'w':
                move(0,7.9); line(1.8,6.4); turn(2.6,6.9,2.8,8.6);
                line(3.4,12.3); line(4.9,7.1); line(5.9,7.9); line(7,12.2);
                turn(8.5,8.7,7.2,7.4); line(9.1,6.3); turn(9.8,9.1,6.7,15.7);
                line(5.5,14.9); line(4.6,10.8); line(3,15.7); line(1.9,14.9);
                line(.9,8.5); line(0,8.3);
                x+=10; break;
            case 'r':
                move(0,7.9); line(1.6,6.6); line(2.7,7.9); line(3.9,6.5);
                line(4.7,7.4); line(4.1,9); line(3.3,8.5); line(2.8,9.2);
                line(2.8,13.3); line(3.6,14.2); line(1.6,15.6); line(.9,14.7);
                line(.9,8.7);
                x+=5; break;
            case 'i':
                move(.6,4.3); line(2.1,2.8); line(3.4,4.2); line(1.9,5.7);
                CGPathCloseSubpath(path);
                move(.25,7.9); line(2.1,6.5); line(3,7.4); line(3,13.4);
                line(3.6,14.1); line(2.1,15.5); line(1,14.4); line(1,8.6);
                x+=4; break;
            case 't':
                // The paired t stems continue below the baseline as two fangs.
                move(0,7.1); line(1.2,7); line(1.2,5.7); line(3.2,4);
                line(3.2,7); line(5,6.8); line(4.3,8.3); line(3.1,8.3);
                turn(2.8,15.3,3.9,18.4); turn(.9,16.3,1.1,11.2); line(1.1,8.4);
                line(-.5,8.4);
                x+=5; break;
            case 'e':
                move(0,8.6); line(3.5,6.5); line(5.6,9.7); line(1.9,12);
                line(2,13.1); line(3.5,14); line(5.3,12.9); line(5.5,13.7);
                line(2.9,15.6); line(.2,14); turn(-.2,12,0,8.6);
                CGPathCloseSubpath(path);
                move(1.9,10.8); line(3.6,9.7); line(2.6,8.1); line(1.9,8.5);
                x+=6; break;
            case 'n':
                move(.15,7.9); line(1.7,6.6); line(2.7,7.9); line(4.4,6.6);
                line(6.1,7.9); line(6,13.5); line(6.9,14.2); line(5.2,15.6);
                line(4,14.6); line(4.1,9); line(3.5,8.5); line(2.7,9.2);
                line(2.7,14.6); line(1.5,15.5); line(.85,14.9); line(.85,8.6);
                x+=7; break;
            case 'l':
                move(-.3,4.1); line(3.5,2.2); turn(3,3.9,3,6.5); line(3,13.1);
                line(3.5,14); line(2,15.6); line(1,14.5); line(1,5);
                x+=4; break;
            case 'b': case 'o': case 'd':
                // Common bowl with a sloping counter and a different ascender at each end.
                if (*s=='b') {
                    move(-1.2,4); line(2.5,2.1); turn(2,4,2,7.4);
                } else {
                    move(0,8.5);
                }
                line(3.5,6.5);
                if (*s=='d') {
                    line(4.1,6.9); turn(4.1,4.6,1.8,3.1); line(5.9,3.9);
                    line(6,13.3); line(6.9,14.2); line(5.1,15.6); line(4,14.6);
                } else {
                    line(5.9,8); turn(6.3,10.6,5.9,13.6);
                }
                line(2.6,15.6); line(.1,14); turn(-.2,11.5,0,8.5);
                if (*s=='b') line(0,4.8);
                CGPathCloseSubpath(path);
                move(2,8.6); line(2,13.2); line(3.4,14.1); line(4.1,13.6);
                line(4.1,9); line(2.7,8.1);
                x+=7; break;
        }
        CGPathCloseSubpath(path);
    }
    return path;
}

void drawInscription(NSRect bounds, NSInteger theme) {
    if (NSIsEmptyRect(bounds)) return;
    static CGPathRef lettering;
    static CGGradientRef ruby[4];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lettering=newInscription();
        const CGFloat colors[][8]={
            {1,.71,.75,1, 1,.20,.32,1},
            {1,.69,.73,1, 1,.25,.36,1},
            {1,.65,.78,1, 1,.23,.43,1},
            {1,.66,.72,1, .98,.22,.36,1}
        };
        for (int i=0;i<4;i++) {
            ruby[i]=CGGradientCreateWithColorComponents(NSColorSpace.sRGBColorSpace.CGColorSpace,colors[i],NULL,2);
        }
    });
    CGContextRef context=NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(context);
    CGContextTranslateCTM(context,NSMinX(bounds),NSMinY(bounds));
    CGContextScaleCTM(context,NSWidth(bounds)/91,NSHeight(bounds)/21);
    CGContextBeginPath(context);
    CGContextAddPath(context,lettering);
    CGContextClip(context);
    CGContextDrawLinearGradient(context,ruby[theme>=0 && theme<=3 ? theme : 0],
                                CGPointMake(0,2),CGPointMake(0,19),0);
    CGContextRestoreGState(context);
}