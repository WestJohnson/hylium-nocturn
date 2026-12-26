#import "Orbit.h"

typedef struct { uint32_t crown, glass, shade, rim, star; } OrbitPalette;
static const OrbitPalette palettes[] = {
    {0xF4EEFF, 0xAD92FF, 0x38256F, 0xD9D1FF, 0x95FFDB}, // Moonlight
    {0xE3FFF2, 0x4EDFCC, 0x10466B, 0xA4F6FF, 0xFFF4BC}, // Aurora
    {0xFADFFF, 0x778EFF, 0x44207F, 0xE7BCFF, 0xFFAFD8}  // Nebula
};

static void inkOrbit(CGContextRef c, uint32_t rgb, CGFloat alpha) {
    CGFloat r=(rgb>>16)/255., g=((rgb>>8)&255)/255., b=(rgb&255)/255.;
    CGContextSetRGBFillColor(c,r,g,b,alpha);
    CGContextSetRGBStrokeColor(c,r,g,b,alpha);
}

static void facet(CGContextRef c, CGPoint a, CGPoint b, CGPoint d, uint32_t rgb, CGFloat alpha) {
    const CGPoint face[]={a,b,d};
    inkOrbit(c,rgb,alpha);
    CGContextAddLines(c,face,3);
    CGContextFillPath(c);
}

static void crystal(CGContextRef c, NSInteger theme, CGFloat phase, CGFloat tilt) {
    // Immutable ramps only. The glint moves across the cut, not the entire button.
    static CGGradientRef glass[3], glint;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGColorSpaceRef space=NSColorSpace.sRGBColorSpace.CGColorSpace;
        for (int i=0; i<3; i++) {
            const uint32_t stops[]={palettes[i].crown,palettes[i].glass,palettes[i].shade};
            CGFloat rgba[12];
            for (int j=0; j<3; j++) {
                rgba[4*j]=(stops[j]>>16)/255.;
                rgba[4*j+1]=((stops[j]>>8)&255)/255.;
                rgba[4*j+2]=(stops[j]&255)/255.;
                rgba[4*j+3]=1;
            }
            glass[i]=CGGradientCreateWithColorComponents(space,rgba,NULL,3);
        }
        const CGFloat beam[]={1,1,1,0, 1,1,1,.83, 1,1,1,0};
        glint=CGGradientCreateWithColorComponents(space,beam,NULL,3);
    });
    const OrbitPalette p=palettes[theme];
    const CGPoint top={0,-10.9}, ne={6.8,-6.2}, east={9.2,.4}, se={6.5,6.4};
    const CGPoint base={0,10.9}, sw={-6.5,6.4}, west={-9.2,.4}, nw={-6.8,-6.2};
    const CGPoint cut[]={top,ne,east,se,base,sw,west,nw};
    const CGPoint a={-3.4+2.5*tilt,-2.8}, b={4.4+1.2*tilt,-.9};
    CGContextSaveGState(c);
    CGContextRotateCTM(c,-.22*tilt);
    CGContextSaveGState(c);
    CGContextAddLines(c,cut,8);
    CGContextClip(c);
    CGContextDrawLinearGradient(c,glass[theme],CGPointMake(-5,-8),CGPointMake(5,8),
                                kCGGradientDrawsBeforeStartLocation|kCGGradientDrawsAfterEndLocation);
    // A crescent of light on the left, a long shadow and a reflected edge on the right.
    facet(c,nw,top,a,0xFFFFFF,.85);
    facet(c,west,nw,a,p.crown,.45);
    facet(c,sw,west,a,p.rim,.78);
    facet(c,sw,a,base,p.glass,.76);
    facet(c,top,ne,b,p.rim,.55);
    facet(c,ne,east,b,p.shade,.48);
    facet(c,east,se,b,p.rim,.60);
    facet(c,b,base,a,p.shade,.36);
    if (tilt>0) {
        CGFloat x=36*phase-18;
        CGContextSetAlpha(c,tilt);
        CGContextDrawLinearGradient(c,glint,CGPointMake(x-4,-1.5),CGPointMake(x+4,1.5),0);
    }
    CGContextRestoreGState(c);
    inkOrbit(c,p.rim,.78);
    CGContextSetLineWidth(c,.75);
    CGContextAddLines(c,cut,8);
    CGContextClosePath(c);
    CGContextStrokePath(c);
    CGContextRestoreGState(c);
}

static void ring(CGContextRef c, OrbitPalette p, CGFloat tilt, BOOL front) {
    CGContextSaveGState(c);
    CGContextRotateCTM(c,-.48+.59*tilt);
    // Opposite halves of the same foreshortened ellipse. The near edge casts
    // a narrow shadow on the crystal so the ribbon stays readable at 1x.
    CGFloat h=(front?1:-1)*(4.3+1.15*tilt);
    for (int i=0; i<=(int)front; i++) {
        CGContextMoveToPoint(c,-15,0);
        CGContextAddCurveToPoint(c,-15,.552*h,-8.28,h,0,h);
        CGContextAddCurveToPoint(c,8.28,h,15,.552*h,15,0);
        if (!front) { inkOrbit(c,p.glass,.85); CGContextSetLineWidth(c,1.2); }
        else if (!i) { inkOrbit(c,0x100D29,.65); CGContextSetLineWidth(c,3.2); }
        else { inkOrbit(c,p.rim,1); CGContextSetLineWidth(c,1.65); }
        CGContextStrokePath(c);
    }
    CGContextRestoreGState(c);
}

void drawOrbit(NSRect bounds, NSInteger theme, CGFloat phase, BOOL hovered) {
    CGContextRef c=NSGraphicsContext.currentContext.CGContext;
    if (!c || NSIsEmptyRect(bounds)) return;
    if (theme<0 || theme>2) theme=0;
    OrbitPalette p=palettes[theme];
    CGFloat scale=MIN(NSWidth(bounds),NSHeight(bounds))/34;
    CGFloat pulse=phase>0 && phase<1 ? 4*phase*(1-phase) : 0;
    CGFloat tilt=pulse*pulse; // Stationary and identical at both endpoints.
    CGContextSaveGState(c);
    CGContextTranslateCTM(c,NSMidX(bounds),NSMidY(bounds));
    CGContextScaleCTM(c,scale,scale);
    CGContextSetLineJoin(c,kCGLineJoinRound);
    if (hovered) {
        NSBezierPath *tile=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(-16.5,-16.5,33,33)
                                                           xRadius:10 yRadius:10];
        inkOrbit(c,p.glass,.16);
        [tile fill];
        inkOrbit(c,p.rim,.28);
        tile.lineWidth=1;
        [tile stroke];
    }
    ring(c,p,tilt,NO);
    crystal(c,theme,phase,tilt);
    ring(c,p,tilt,YES);

    // A small four-point guide star, held clear of the moving ring.
    CGContextTranslateCTM(c,-10.6,-9.5-tilt);
    CGFloat ray=(hovered?3.9:3.2)+.75*tilt;
    inkOrbit(c,p.star,1);
    CGContextMoveToPoint(c,0,-ray);
    CGContextAddQuadCurveToPoint(c,.55,-.6,ray,0);
    CGContextAddQuadCurveToPoint(c,.55,.6,0,ray);
    CGContextAddQuadCurveToPoint(c,-.55,.6,-ray,0);
    CGContextAddQuadCurveToPoint(c,-.55,-.6,0,-ray);
    CGContextFillPath(c);
    CGContextRestoreGState(c);
}
