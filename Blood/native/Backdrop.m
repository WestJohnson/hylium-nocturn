#import "Backdrop.h"

NSString *themeName(NSInteger theme) {
    switch (theme) {
        case 1: return @"Aurora";
        case 2: return @"Nebula";
        case 3: return @"Moonlight";
        default: return @"Nocturne";
    }
}

NSColor *themeInk(NSInteger theme, NSInteger index) {
    // Blood's Canvas slots: canvas, rail, panel, rule, text, quiet, accent, working,
    // blocked, error, stale, selection, track, chart, working row, inspector scrim.
    static const uint32_t rgb[][16]={
        {0x100D12,0x0D0A0E,0x1D171E,0x40313D,0xF9EFF2,0xC4B3BE,0xFF8499,0x8EE0CA,
         0xEBDD9C,0xFF7792,0xC7A0DA,0x3D1B29,0x302430,0xF96280,0x182321,0x060407},
        {0x111B20,0x0D161A,0x1C2B31,0x34464C,0xF1F9F8,0xB2C4C9,0x93E0E9,0x94E5BC,
         0xEEDD9F,0xF7ABBD,0xD7BAED,0x21404A,0x2D4049,0xA4C7FF,0x162F2D,0x040D10},
        {0x141426,0x101020,0x22223A,0x3B3B57,0xF7F4FF,0xC1BFD9,0xD0B7FF,0x95E0C9,
         0xF1DEA3,0xFFAFCB,0xE4B7E7,0x393258,0x333451,0xA6BFFF,0x1B2D38,0x09081A},
        {0x18191D,0x141519,0x222329,0x383A43,0xF2F3F8,0xB0B4C2,0xC5B6FF,0x93DEC5,
         0xEBDD9C,0xF6A9BC,0xD9B9E6,0x312E43,0x2F323C,0x9CC8F6,0x1D2929,0x08090D}
    };
    static NSColor *colors[4][16];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (int t=0; t<4; t++) {
            for (int i=0; i<16; i++) {
                uint32_t v=rgb[t][i];
                colors[t][i]=[NSColor colorWithSRGBRed:(v>>16)/255. green:((v>>8)&255)/255.
                                                  blue:(v&255)/255. alpha:i==15?.67:1];
            }
        }
    });
    if (theme<0 || theme>3) theme=0;
    if (index<0 || index>15) index=4;
    return colors[theme][index];
}

// Only the small sRGB ramps are retained. Fade to the same hue at zero alpha.
static CGGradientRef newLight(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    const CGFloat stops[]={r,g,b,a, r,g,b,.46*a, r,g,b,.1*a, r,g,b,0};
    const CGFloat locations[]={0,.44,.78,1};
    return CGGradientCreateWithColorComponents(NSColorSpace.sRGBColorSpace.CGColorSpace,stops,locations,4);
}

static void glow(CGContextRef c, CGGradientRef light, CGFloat x, CGFloat y, CGFloat rx, CGFloat ry) {
    CGContextSaveGState(c);
    CGContextTranslateCTM(c,x,y);
    CGContextScaleCTM(c,rx,ry);
    CGContextDrawRadialGradient(c,light,CGPointZero,0,CGPointZero,1,0);
    CGContextRestoreGState(c);
}

static void aurora(CGContextRef c, CGFloat w) {
    static CGGradientRef teal, mint;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        teal=newLight(.16,.83,.84,.14);
        mint=newLight(.47,1,.76,.12);
    });
    glow(c,teal,.42*w,76,.71*w,240);

    // Two crossing folds with a luminous lower edge and a soft falloff above.
    CGContextSaveGState(c);
    CGContextMoveToPoint(c,0,148);
    CGContextAddCurveToPoint(c,.19*w,126,.22*w,7,.47*w,35);
    CGContextAddCurveToPoint(c,.68*w,59,.79*w,-12,w,-26);
    CGContextAddLineToPoint(c,0,-26);
    CGContextClip(c);
    glow(c,mint,.34*w,42,.38*w,103);
    CGContextRestoreGState(c);

    CGContextMoveToPoint(c,0,82);
    CGContextAddCurveToPoint(c,.20*w,108,.36*w,36,.50*w,28);
    CGContextAddCurveToPoint(c,.65*w,19,.75*w,54,w,-30);
    CGContextAddLineToPoint(c,0,-30);
    CGContextClip(c);
    glow(c,teal,.59*w,27,.42*w,96);
}

static void nebula(CGContextRef c, CGFloat w) {
    static CGGradientRef periwinkle, lilac;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        periwinkle=newLight(.48,.56,1,.17);
        lilac=newLight(.85,.53,1,.13);
    });
    glow(c,periwinkle,.27*w,22,.53*w,260);
    glow(c,lilac,.60*w,121,.48*w,173);

    // Keep the orbital tilt and hairline weight independent of the window width.
    CGContextSaveGState(c);
    CGContextConcatCTM(c,CGAffineTransformMake(1,-106/w,0,1,.52*w,119));
    CGContextSetLineWidth(c,.75);
    CGContextSetRGBStrokeColor(c,.76,.74,1,.16);
    CGContextStrokeEllipseInRect(c,CGRectMake(-.37*w,-84,.74*w,168));
    CGContextSetRGBStrokeColor(c,.76,.74,1,.09);
    CGContextStrokeEllipseInRect(c,CGRectMake(-.45*w,-113,.90*w,226));
    CGContextRestoreGState(c);

    static const struct { CGFloat x,y,r; } stars[]={
        {.18,14,.7},{.236,58,1},{.275,35,.65},{.33,16,1.2},{.40,62,.8},
        {.456,22,.8},{.523,70,.7},{.581,10,1},{.746,65,.85},{.884,15,.65}
    };
    CGContextSetRGBFillColor(c,.85,.85,1,.16);
    for (size_t i=0; i<sizeof(stars)/sizeof(stars[0]); i++) {
        CGFloat r=stars[i].r;
        CGContextFillEllipseInRect(c,CGRectMake(w*stars[i].x-r,stars[i].y-r,2*r,2*r));
    }
}

// Nocturne artwork is in points around the moon's center, y down.
static const CGFloat moonRadius=30, bayWidth=44;

static void addCircle(CGMutablePathRef p, CGFloat x, CGFloat y, CGFloat r) {
    CGPathAddEllipseInRect(p,NULL,CGRectMake(x-r,y-r,2*r,2*r));
}

static CGGradientRef newRamp(const CGFloat *stops, const CGFloat *at, size_t count) {
    return CGGradientCreateWithColorComponents(NSColorSpace.sRGBColorSpace.CGColorSpace,stops,at,count);
}

static void paint(CGContextRef c, CGPathRef p, CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    CGContextSetRGBFillColor(c,r,g,b,a);
    CGContextAddPath(c,p); CGContextFillPath(c);
}

static void engrave(CGContextRef c, CGPathRef p, CGFloat width, CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    CGContextSetLineWidth(c,width);
    CGContextSetRGBStrokeColor(c,r,g,b,a);
    CGContextAddPath(c,p); CGContextStrokePath(c);
}

static void bloodMoon(CGContextRef c) {
    static CGGradientRef corona, surface, umbra;
    static CGMutablePathRef disc, seas, pits, lips, rays, hatch, limb, dial, points;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const CGFloat halo[]={.90,.16,.27,.38, .78,.10,.21,.13, .70,.07,.18,0};
        const CGFloat haloAt[]={0,.36,1};
        corona=newRamp(halo,haloAt,3);
        const CGFloat garnet[]={.88,.25,.29,1, .66,.10,.17,1, .40,.04,.10,1, .24,.02,.07,1};
        const CGFloat garnetAt[]={0,.34,.72,1};
        surface=newRamp(garnet,garnetAt,4);
        const CGFloat shade[]={.05,.02,.05,.90, .06,.02,.05,.74, .08,.01,.04,0};
        const CGFloat shadeAt[]={0,.52,1};
        umbra=newRamp(shade,shadeAt,3);

        disc=CGPathCreateMutable(); addCircle(disc,0,0,moonRadius);

        seas=CGPathCreateMutable();
        CGPathMoveToPoint(seas,NULL,-19,-9);
        CGPathAddCurveToPoint(seas,NULL,-15,-20,-3,-21,1,-14);
        CGPathAddCurveToPoint(seas,NULL,4,-9,-3,-7,-4,-2);
        CGPathAddCurveToPoint(seas,NULL,-5,5,-12,3,-15,8);
        CGPathAddCurveToPoint(seas,NULL,-20,9,-22,-1,-19,-9);
        CGPathMoveToPoint(seas,NULL,6,-15);
        CGPathAddCurveToPoint(seas,NULL,12,-19,19,-12,17,-6);
        CGPathAddCurveToPoint(seas,NULL,22,-2,20,6,14,5);
        CGPathAddCurveToPoint(seas,NULL,10,4,12,-2,8,-4);
        CGPathAddCurveToPoint(seas,NULL,3,-7,3,-12,6,-15);
        CGPathMoveToPoint(seas,NULL,-5,10);
        CGPathAddCurveToPoint(seas,NULL,-1,6,6,8,5,12);
        CGPathAddCurveToPoint(seas,NULL,4,16,-6,16,-5,10);

        // Craters flatten toward the limb. The far lip catches the light.
        static const struct { CGFloat x,y,r; } craters[]={
            {9,18,2.8},{18,12,2.2},{23,3,1.7},{1,22,1.8},{14,23,1.4},{12,10,1.5},{22,-9,1.5},
            {-8,19,2.1},{-17,14,1.6},{3,3,1.6},{-1,-24,1.5},{12,-22,1.3},{17,18,.9},{6,13,.8},
            {20,8,.8},{8,26,.8},{-12,-6,1.2},{25,10,.9},{3,-3,.7},{-3,16,.7}
        };
        pits=CGPathCreateMutable(); lips=CGPathCreateMutable();
        for (size_t i=0; i<sizeof(craters)/sizeof(craters[0]); i++) {
            CGFloat x=craters[i].x, y=craters[i].y, d=hypot(x,y)/moonRadius;
            CGAffineTransform t=CGAffineTransformMakeTranslation(x,y);
            t=CGAffineTransformRotate(t,atan2(y,x));
            t=CGAffineTransformScale(t,sqrt(1-d*d),1);
            CGPathAddEllipseInRect(pits,&t,CGRectMake(-craters[i].r,-craters[i].r,2*craters[i].r,2*craters[i].r));
            CGFloat facing=M_PI_4-atan2(y,x);
            CGMutablePathRef lip=CGPathCreateMutable();
            CGPathAddArc(lip,&t,0,0,craters[i].r,facing-1.25,facing+1.25,false);
            CGPathAddPath(lips,NULL,lip); CGPathRelease(lip);
        }

        // Ejecta from the largest crater, then burin lines that follow the sphere.
        rays=CGPathCreateMutable();
        for (int i=0; i<13; i++) {
            CGFloat a=i*2*M_PI/13+.16, end=i%3==0?17:i%3==1?10:6.5;
            CGPathMoveToPoint(rays,NULL,9+3.6*cos(a),18+3.6*sin(a));
            CGPathAddLineToPoint(rays,NULL,9+end*cos(a),18+end*sin(a));
        }
        hatch=CGPathCreateMutable();
        const CGAffineTransform tilt=CGAffineTransformMakeRotation(-M_PI_4);
        for (int i=-9; i<=9; i++) {
            CGFloat y=i*3, half=sqrt(moonRadius*moonRadius-y*y);
            CGPathMoveToPoint(hatch,&tilt,-half,y);
            CGPathAddQuadCurveToPoint(hatch,&tilt,0,y+7,half,y);
        }

        // A thin lit crescent, wound to subtract the offset circle.
        limb=CGPathCreateMutable();
        addCircle(limb,0,0,moonRadius); addCircle(limb,-1.1,-1.1,moonRadius-.35);

        dial=CGPathCreateMutable(); points=CGPathCreateMutable();
        addCircle(dial,0,0,33.5);
        for (int i=0; i<72; i++) {
            if (i%18==0) continue;
            CGFloat a=i*M_PI/36, end=i%6==0?36.8:35;
            CGPathMoveToPoint(dial,NULL,33.5*cos(a),33.5*sin(a));
            CGPathAddLineToPoint(dial,NULL,end*cos(a),end*sin(a));
        }
        for (int i=0; i<4; i++) {
            const CGAffineTransform t=CGAffineTransformMakeRotation(i*M_PI_2);
            CGPathMoveToPoint(points,&t,31.6,0);
            CGPathAddQuadCurveToPoint(points,&t,33.6,-.5,34,-2.1);
            CGPathAddQuadCurveToPoint(points,&t,34.6,-.5,37.8,0);
            CGPathAddQuadCurveToPoint(points,&t,34.6,.5,34,2.1);
            CGPathAddQuadCurveToPoint(points,&t,33.6,.5,31.6,0);
        }
    });

    CGContextDrawRadialGradient(c,corona,CGPointZero,moonRadius-1,CGPointZero,47,0);
    engrave(c,dial,.5,.95,.66,.70,.42);
    paint(c,points,.98,.74,.77,.78);

    CGContextSaveGState(c);
    CGContextAddPath(c,disc); CGContextClip(c);
    CGContextDrawRadialGradient(c,surface,CGPointMake(15,15),0,CGPointMake(15,15),52,kCGGradientDrawsAfterEndLocation);
    paint(c,seas,.17,.01,.06,.46);
    engrave(c,rays,.45,1,.67,.66,.34);
    paint(c,pits,.15,.01,.05,.58);
    engrave(c,lips,.55,1,.66,.65,.66);
    engrave(c,hatch,.4,.12,0,.04,.42);
    CGContextDrawRadialGradient(c,umbra,CGPointMake(-15,-15),0,CGPointMake(-15,-15),43,0);
    CGContextAddPath(c,limb); CGContextSetRGBFillColor(c,1,.70,.69,.92); CGContextEOFillPath(c);
    CGContextRestoreGState(c);
    engrave(c,disc,.5,.82,.24,.33,.55);
}

// One lancet bay: moulded arch, cusped head, sill and a pendant quatrefoil.
static void arcade(CGContextRef c, NSInteger bays) {
    static CGMutablePathRef tracery, foils, rims, phases[4];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tracery=CGPathCreateMutable();
        for (int i=0; i<2; i++) {
            CGFloat half=19-3*i, top=-27+4.5*i;
            CGPathMoveToPoint(tracery,NULL,-half,21);
            CGPathAddLineToPoint(tracery,NULL,-half,-3);
            CGPathAddCurveToPoint(tracery,NULL,-half,-14,-half*.45,-21+3*i,0,top);
            CGPathAddCurveToPoint(tracery,NULL,half*.45,-21+3*i,half,-14,half,-3);
            CGPathAddLineToPoint(tracery,NULL,half,21);
        }
        CGPathMoveToPoint(tracery,NULL,-16,-3);
        CGPathAddCurveToPoint(tracery,NULL,-14,-10,-8,-11,-6.5,-6.5);
        CGPathAddCurveToPoint(tracery,NULL,-8,-13,-4,-17,0,-17.5);
        CGPathAddCurveToPoint(tracery,NULL,4,-17,8,-13,6.5,-6.5);
        CGPathAddCurveToPoint(tracery,NULL,8,-11,14,-10,16,-3);
        for (int i=0; i<2; i++) {
            CGPathMoveToPoint(tracery,NULL,-22,21+2.5*i);
            CGPathAddLineToPoint(tracery,NULL,22,21+2.5*i);
        }

        foils=CGPathCreateMutable();
        for (int i=0; i<4; i++) addCircle(foils,1.3*cos(i*M_PI_2),16+1.3*sin(i*M_PI_2),1.15);
        CGPathMoveToPoint(foils,NULL,-22,-24);
        CGPathAddQuadCurveToPoint(foils,NULL,-22,-20,-19.6,-20);
        CGPathAddQuadCurveToPoint(foils,NULL,-22,-20,-22,-16);
        CGPathAddQuadCurveToPoint(foils,NULL,-22,-20,-24.4,-20);
        CGPathAddQuadCurveToPoint(foils,NULL,-22,-20,-22,-24);
        CGPathCloseSubpath(foils);

        rims=CGPathCreateMutable(); addCircle(rims,0,4,6.2);
        // From gibbous beside the moon to a hairline crescent at the far end.
        static const CGFloat terminator[]={-.55,.05,.52,.80};
        for (int i=0; i<4; i++) {
            phases[i]=CGPathCreateMutable();
            CGPathAddArc(phases[i],NULL,0,4,5,-M_PI_2,M_PI_2,false);
            CGAffineTransform t=CGAffineTransformMakeTranslation(0,4);
            t=CGAffineTransformScale(t,terminator[i],1);
            CGPathAddArc(phases[i],&t,0,0,5,M_PI_2,-M_PI_2,true);
            CGPathCloseSubpath(phases[i]);
        }
    });
    static const CGFloat fade[]={.62,.46,.31,.18};
    CGContextSaveGState(c);
    CGContextTranslateCTM(c,-43-bayWidth/2,0);
    for (NSInteger i=0; i<bays; i++) {
        engrave(c,tracery,.6,.86,.55,.62,fade[i]);
        engrave(c,rims,.45,.86,.55,.62,fade[i]);
        paint(c,foils,.92,.62,.67,fade[i]);
        paint(c,phases[i],.80,.17,.27,MIN(1,fade[i]*1.45));
        CGContextTranslateCTM(c,-bayWidth,0);
    }
    CGContextRestoreGState(c);
}

static void nocturne(CGContextRef c, CGFloat width, NSInteger tab, BOOL namedBot) {
    // Reserve the tab strip on Usage and the long profile name on Overview.
    const CGFloat right=width-(tab==3?138:tab==4?440:488);
    const CGFloat x=right-52, title=tab==3?878:tab==4?486:namedBot?width-500:440;
    if (x-moonRadius<title) return;
    NSInteger bays=(NSInteger)floor((x-43-title)/bayWidth);
    CGContextClipToRect(c,CGRectMake(title,0,right-title,76));
    CGContextTranslateCTM(c,x,38);
    arcade(c,MAX(0,MIN(4,bays)));
    bloodMoon(c);
}

void drawBackdrop(NSInteger theme, NSRect bounds) {
    drawBoardBackdrop(theme,bounds,0,NO);
}

void drawBoardBackdrop(NSInteger theme, NSRect bounds, NSInteger tab, BOOL namedBot) {
    CGContextRef c=NSGraphicsContext.currentContext.CGContext;
    if (!c || NSIsEmptyRect(bounds)) return;
    CGContextSaveGState(c);
    CGContextSetFillColorWithColor(c,themeInk(theme,0).CGColor);
    CGContextFillRect(c,bounds);
    if (theme<1 || theme>3) {
        CGContextTranslateCTM(c,NSMinX(bounds),NSMinY(bounds));
        nocturne(c,NSWidth(bounds),tab,namedBot);
        CGContextRestoreGState(c);
        return;
    }
    // Leave the opaque rail and the scrolling body out of the lighting pass.
    const CGFloat rail=208, w=NSWidth(bounds)-rail;
    if (w>0 && (theme==1 || theme==2)) {
        CGContextTranslateCTM(c,NSMinX(bounds)+rail,NSMinY(bounds));
        CGContextClipToRect(c,CGRectMake(0,0,w,MIN(NSHeight(bounds),316)));
        if (theme==1) aurora(c,w);
        else nebula(c,w);
    }
    CGContextRestoreGState(c);
}