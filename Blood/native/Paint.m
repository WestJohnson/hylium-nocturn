#import "Board.h"
#import "Providers.h"
#import "Backdrop.h"
#import "Inscription.h"
#import "Fleet.h"

// Synchronous drawing callbacks only. No data is retained between frames.
static __weak Board *current;
static NSInteger liveTheme;
NSColor *ink(I color) { return themeInk(liveTheme,color); }
static NSString *string(const uint8_t *p,size_t n) {
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
}
static void text(I x,I y,I w,I style,I color,NSString *label) {
    if (w<=0) return;
    static NSMutableDictionary *cache;
    if (!cache) cache=[NSMutableDictionary dictionary];
    NSNumber *key=@(liveTheme*100000+style*16+color);
    NSDictionary *attr=cache[key];
    I size=style%100;
    if (!attr) {
        NSFontWeight weight=(style/100)%2?NSFontWeightSemibold:NSFontWeightRegular;
        NSFont *font=(style/200)%2?[NSFont monospacedDigitSystemFontOfSize:size weight:weight]:[NSFont systemFontOfSize:size weight:weight];
        if (liveTheme==0 && size>=16 && style<200) {
            NSFontDescriptor *serif=[font.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignSerif];
            if (serif) font=[NSFont fontWithDescriptor:serif size:size] ?: font;
        }
        NSMutableParagraphStyle *p=[NSMutableParagraphStyle new]; p.lineBreakMode=NSLineBreakByTruncatingTail;
        p.alignment=style>=400?NSTextAlignmentRight:NSTextAlignmentLeft;
        attr=@{NSFontAttributeName:font,NSForegroundColorAttributeName:ink(color),NSParagraphStyleAttributeName:p};
        cache[key]=attr;
    }
    [label ?: @"—" drawInRect:NSMakeRect(x,y,w,size*1.55) withAttributes:attr];
}
void ad_signature(I x,I y,I w,I h) { drawInscription(NSMakeRect(x,y,w,h),liveTheme); }
void ad_text(I x,I y,I w,I style,I color,const uint8_t *p,size_t n) { text(x,y,w,style,color,string(p,n)); }
void ad_box(I x,I y,I w,I h,I radius,I color) {
    if (w<1 || h<1) return;
    if (x==0 && y==0 && color==0 && !radius) { Board *board=current;
        drawBoardBackdrop(liveTheme,NSMakeRect(0,0,w,h),board->s.tab,board->s.tab==0 && board->s.bot && !board->s.masked); return; }
    [ink(color) setFill]; NSRect r=NSMakeRect(x,y,w,h);
    if (!radius) NSRectFillUsingOperation(r,NSCompositingOperationSourceOver);
    else [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}
void ad_icon(I x,I y,I size,I color,const uint8_t *p,size_t n) {
    NSString *symbol=string(p,n);
    if ([symbol isEqual:@"signal"]) {
        static NSImage *mark;
        if (!mark) mark=[[NSImage alloc] initWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"Hylium" ofType:@"svg"] ?: @"Resources/Hylium.svg"];
        [mark drawInRect:NSMakeRect(x,y,size,size*mark.size.height/MAX(1,mark.size.width)) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        return;
    }
    static NSMutableDictionary *icons;
    if (!icons) icons=[NSMutableDictionary dictionary];
    NSString *key=[symbol stringByAppendingFormat:@"-%lld-%lld",size,liveTheme*16+color];
    NSImage *img=icons[key];
    if (!img) {
        NSImageSymbolConfiguration *cfg=[NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium];
        cfg=[cfg configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ink(color)]]];
        img=[[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] imageWithSymbolConfiguration:cfg];
        if (!img) return;
        icons[key]=img;
    }
    NSSize d=img.size; double factor=size/MAX(d.width,d.height);
    NSRect box=NSMakeRect(x+(size-factor*d.width)/2,y+(size-factor*d.height)/2,d.width*factor,d.height*factor);
    [img drawInRect:box fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
NSString *displayCount(I value) {
    if (value<0) return @"—";
    // Main-thread formatter shared by the inspector and tap-through details.
    static NSNumberFormatter *numbers;
    if (!numbers) {
        numbers=[NSNumberFormatter new]; numbers.numberStyle=NSNumberFormatterDecimalStyle;
        numbers.usesGroupingSeparator=YES; numbers.maximumFractionDigits=0;
    }
    return [numbers stringFromNumber:@(value)];
}
static NSString *field(I i,I key) {
    if (key==85) return providerName(i);
    if (key==12) return displayCount(i);
    Board *b=current;
    Snapshot *d=b->snapshot;
    if (key==9 || key==10) {
        time_t t=i;
        if (key==9 && t<=0) return nil;
        struct tm tm;
        if (key==10) { t=b->s.now; localtime_r(&t,&tm); tm.tm_mday+=i; tm.tm_isdst=-1; mktime(&tm); }
        else localtime_r(&t,&tm);
        char value[64]; strftime(value,sizeof value,key==9?"%b %e, %H:%M:%S":"%m/%d",&tm);
        return @(value);
    }
    if (key>=80 && key<=84) return [b->fleet field:i key:key];
    if (key==11) return b->search.stringValue;
    if (!d) return nil;
    if (b->s.masked && key!=3) { if (b->qa) abort(); return nil; }
    if (key==7 || key==8) {
        NSArray *names=key==7?d->bots:d->projects;
        return i>0 && i<=(I)names.count ? names[i-1] : nil;
    }
    if (i<0 || i>=(I)d->items.count) return nil;
    Metadata *m=d->items[i];
    switch (key) {case 0:return m->agent; case 1:return m->task; case 2:return m->project; case 3:return m->model; default:return nil;}
}
void ad_field(I x,I y,I w,I style,I color,I i,I key) { text(x,y,w,style,color,field(i,key)); }
bool ad_has(I i,I key) {return field(i,key).length!=0;}
void ad_hit(I x,I y,I w,I h,I event,I value) {
    Board *b=current;
    Target hit={NSIntersectionRect(b->clip,NSMakeRect(x,y,w,h)),event,value};
    if (!NSIsEmptyRect(hit.rect)) [b->hits appendBytes:&hit length:sizeof hit];
}
void ad_clip(I x,I y,I w,I h) {
    Board *b=current;
    [NSGraphicsContext saveGraphicsState]; b->clip=NSMakeRect(x,y,w,h); NSRectClip(b->clip);
}
void ad_end(void) { Board *b=current; [NSGraphicsContext restoreGraphicsState]; b->clip=b.bounds; }
void ad_tip(I x,I y,I w,I h,I value,I day) {
    Board *b=current; if (b->s.progress<1000) return;
    NSString *tip=value<0 ? @"Unavailable" : [NSString stringWithFormat:@"%@ %@",displayCount(value),value==1?@"token":@"tokens"];
    if (day!=99) tip=[NSString stringWithFormat:@"%@ · %@",field(day,10),tip];
    [b->tips addObject:tip];
    [b addToolTipRect:NSMakeRect(x,y,w,h) owner:tip userData:NULL];
}
void paint(Board *b) {
    liveTheme=b->theme; current=b; b->hits.length=0; [b removeAllToolTips]; [b->tips removeAllObjects]; b->clip=b.bounds;
    Snapshot *d=b->snapshot;
    const dashboard_Record *rows=d ? (b->searched ?: d->records).bytes : NULL;
    // Account checks finish independently of the local session snapshot.
    dashboard_State frame=b->s;
    if (frame.tab==3 && frame.billing==1 && !b->qa && !frame.paused) frame.now=time(NULL);
    dashboard_draw(&frame,rows,d?d->items.count:0,b->entries.bytes,b->count,b->totals.bytes,b->totals.length/sizeof(I),b->samples,b->nSamples,
        d?d->meters.bytes:NULL,d?d->meters.length/sizeof(dashboard_Meter):0,b->account.bytes,b->account.length/sizeof(I),
        b->fleet->metrics.bytes,b->fleet->metrics.length/sizeof(I), b->providers.bytes,b->providers.length/sizeof(I));
    checked(); current=nil;
}