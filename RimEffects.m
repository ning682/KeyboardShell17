// Additive contour only: the original keyboard drawing and input paths are untouched.
// Intensities follow GlassPlatter's rim/shadow reference, each multiplied by 1.15.
#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static const CGFloat KSGGain = 1.15;
static const CGFloat KSGRadius = 30.0;
static NSMapTable<UIView *, UIView *> *KSGOverlays;

@interface KSGContour : UIView
@property(nonatomic) CGRect shape;
@property(nonatomic) BOOL dark;
@property(nonatomic) BOOL bottomCorners;
@end
@implementation KSGContour
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        self.accessibilityElementsHidden = YES;
        self.clipsToBounds = NO;
    }
    return self;
}
- (void)drawRect:(CGRect)unused {
    (void)unused;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx || CGRectIsEmpty(self.shape)) return;
    UIRectCorner corners = UIRectCornerTopLeft | UIRectCornerTopRight;
    if (self.bottomCorners) corners |= UIRectCornerBottomLeft | UIRectCornerBottomRight;
    UIBezierPath *edge = [UIBezierPath bezierPathWithRoundedRect:self.shape byRoundingCorners:corners
                                                   cornerRadii:CGSizeMake(KSGRadius, KSGRadius)];
    // Keep the interior fully transparent: clip the cast shadow to the outside.
    CGContextSaveGState(ctx);
    UIBezierPath *outside = [UIBezierPath bezierPathWithRect:self.bounds];
    [outside appendPath:edge];
    outside.usesEvenOddFillRule = YES;
    [outside addClip];
    CGContextSetShadowWithColor(ctx, CGSizeMake(0, 8.03), 2.8, [UIColor colorWithWhite:0 alpha:0.012*KSGGain].CGColor);
    [[UIColor blackColor] setFill];
    [edge fill];
    CGContextRestoreGState(ctx);

    CGFloat scale = self.window.screen.scale > 0 ? self.window.screen.scale : UIScreen.mainScreen.scale;
    const CGFloat light[] = {43,30,17,6,4,3,2,2,1,1};
    const CGFloat dark[] = {53,38,25,10,8,7,6,5,4,4,3,3,2,2,2,1,1};
    const CGFloat *glow = self.dark ? dark : light;
    NSUInteger count = self.dark ? 17 : 10;
    // The same single rounded-rectangle path drives dark rim and bright rim.
    for (NSUInteger i=0; i<2; i++) {
        CGFloat d=(CGFloat)i/scale;
        UIBezierPath *p=[UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.shape,d,d)
                                               byRoundingCorners:corners cornerRadii:CGSizeMake(MAX(0,KSGRadius-d),MAX(0,KSGRadius-d))];
        p.lineWidth=1/scale;
        [[UIColor colorWithWhite:0 alpha:(self.dark ? 0.20 : 0.12)*KSGGain/(i+1)] setStroke];
        [p stroke];
    }
    CGContextSaveGState(ctx);
    CGFloat band=(count+1)/scale;
    CGRect frame=self.shape;
    CGContextAddRect(ctx,CGRectMake(frame.origin.x,frame.origin.y,frame.size.width,band));
    CGContextAddRect(ctx,CGRectMake(frame.origin.x,CGRectGetMaxY(frame)-band,frame.size.width,band));
    CGContextClip(ctx);
    for (NSUInteger i=0; i<count; i++) {
        CGFloat d=((CGFloat)i+0.5)/scale;
        CGRect inset=CGRectInset(frame,d,d);
        if (CGRectIsEmpty(inset)) break;
        UIBezierPath *p=[UIBezierPath bezierPathWithRoundedRect:inset byRoundingCorners:corners
                                                    cornerRadii:CGSizeMake(MAX(0,KSGRadius-d),MAX(0,KSGRadius-d))];
        p.lineWidth=1/scale;
        [[UIColor colorWithWhite:1 alpha:MIN(1,glow[i]*KSGGain/255.0)] setStroke];
        [p stroke];
    }
    CGContextRestoreGState(ctx);
}
@end

void KSGInitializeContours(void) { KSGOverlays=[NSMapTable weakToStrongObjectsMapTable]; }
void KSGRefreshContours(NSMapTable<UIWindow *,UIView *> *frontLayouts,
                        NSMapTable<UIWindow *,UIView *> *frontPlanes) {
    NSMutableSet<UIView *> *seen=[NSMutableSet set];
    for (UIWindow *window in frontLayouts.keyEnumerator.allObjects) {
        UIView *layout=[frontLayouts objectForKey:window];
        UIView *plane=[frontPlanes objectForKey:window];
        KSKThemeState *state=[states objectForKey:window];
        if (!layout || !plane || !Current(state) || IsSecure(layout,KeyboardImpl(layout)) ||
            PreparingSnapshot(window) || Flag(layout,@selector(isTrackpadMode)) ||
            Flag(KeyboardImpl(layout),@selector(isTrackpadMode))) continue;
        CGRect surface=KeyboardSurfaceBounds(plane,window);
        if (CGRectIsNull(surface) || CGRectIsEmpty(surface) || surface.size.width<210 || surface.size.height<80) continue;
        [seen addObject:layout];
        CGFloat margin=18;
        CGRect frame=CGRectInset(surface,-margin,-margin);
        KSGContour *view=(KSGContour *)[KSGOverlays objectForKey:layout];
        if (!view) {
            view=[[KSGContour alloc] initWithFrame:frame];
            [KSGOverlays setObject:view forKey:layout];
            NSLog(@"[KeyboardShell17] contour attached %@",NSStringFromClass(layout.class));
        }
        if (view.superview!=window) { [view removeFromSuperview]; [window addSubview:view]; }
        BOOL dark=Palette(plane).base==Dark.base;
        BOOL bottom=CGRectGetMaxY(surface)<CGRectGetMaxY(window.bounds)-10;
        CGRect shape=CGRectOffset(surface,-frame.origin.x,-frame.origin.y);
        if (!CGRectEqualToRect(view.frame,frame) || !CGRectEqualToRect(view.shape,shape) ||
            view.dark!=dark || view.bottomCorners!=bottom) {
            view.frame=frame; view.shape=shape; view.dark=dark; view.bottomCorners=bottom;
            [view setNeedsDisplay];
        }
    }
    for (UIView *layout in KSGOverlays.keyEnumerator.allObjects) {
        if ([seen containsObject:layout]) continue;
        UIView *view=[KSGOverlays objectForKey:layout];
        [view removeFromSuperview];
        [KSGOverlays removeObjectForKey:layout];
    }
}
