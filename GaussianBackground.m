// Native compositor backdrop. One layer per active keyboard window; no capture,
// refraction, saturation or per-key blur.
#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

@interface KSGGaussianSurface : UIView
@property(nonatomic,strong) CALayer *backdrop;
@property(nonatomic) BOOL ready;
@end
@implementation KSGGaussianSurface
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.backgroundColor=UIColor.clearColor;
        self.opaque=NO;
        self.userInteractionEnabled=NO;
        self.isAccessibilityElement=NO;
        self.accessibilityElementsHidden=YES;
        Class layerClass=NSClassFromString(@"CABackdropLayer");
        Class filterClass=NSClassFromString(@"CAFilter");
        SEL factory=NSSelectorFromString(@"filterWithType:");
        if (!layerClass || ![filterClass respondsToSelector:factory]) return self;
        @try {
            id filter=((id(*)(id,SEL,id))objc_msgSend)(filterClass,factory,@"gaussianBlur");
            if (!filter) return self;
            [filter setValue:@15.0 forKey:@"inputRadius"];
            [filter setValue:@YES forKey:@"inputNormalizeEdges"];
            CALayer *backdrop=[layerClass layer];
            [backdrop setValue:@YES forKey:@"windowServerAware"];
            [backdrop setValue:@NO forKey:@"layerUsesCoreImageFilters"];
            [backdrop setValue:@0.5 forKey:@"scale"];
            backdrop.filters=@[filter];
            backdrop.actions=@{@"bounds":[NSNull null],@"position":[NSNull null]};
            [self.layer addSublayer:backdrop];
            self.backdrop=backdrop;
            self.ready=YES;
        } @catch (NSException *exception) {
            NSLog(@"[KeyboardShell17] gaussian setup failed %@",exception.name);
            [self.backdrop removeFromSuperlayer];
            self.backdrop=nil;
        }
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.backdrop.frame=self.bounds;
}
@end

static NSMapTable<UIWindow *,KSGGaussianSurface *> *KSGGaussianSurfaces;
static NSMapTable<UIView *,UIColor *> *KSGOriginalBackgrounds;
static NSMapTable<UIVisualEffectView *, UIVisualEffect *> *KSGOriginalEffects;
static NSMutableSet<UIView *> *KSGSeenBackgrounds;
static NSMutableSet<UIVisualEffectView *> *KSGSeenEffects;

BOOL KSGGaussianActive(UIWindow *window) {
    // Background replacement mode is independent of filter setup success.
    return [KSGGaussianSurfaces objectForKey:window] != nil;
}
UIColor *KSGKeyboardBackground(UIWindow *window, KSKPalette palette) {
    return KSGGaussianActive(window) ? UIColor.clearColor : Color(palette.base,1);
}
static void KSGClearHost(UIView *host) {
    if (!host) return;
    if (!KSGSeenBackgrounds) KSGSeenBackgrounds=[NSMutableSet set];
    [KSGSeenBackgrounds addObject:host];
    UIColor *current=host.backgroundColor;
    if (![KSGOriginalBackgrounds objectForKey:host] ||
        (current && CGColorGetAlpha(current.CGColor)>0.001))
        [KSGOriginalBackgrounds setObject:current ?: UIColor.clearColor forKey:host];
    host.backgroundColor=UIColor.clearColor;
}
void KSGRefreshGaussian(NSMapTable<UIWindow *,UIView *> *frontLayouts,
                         NSMapTable<UIWindow *,UIView *> *frontPlanes) {
    if (!KSGGaussianSurfaces) KSGGaussianSurfaces=[NSMapTable weakToStrongObjectsMapTable];
    if (!KSGOriginalBackgrounds) KSGOriginalBackgrounds=[NSMapTable weakToStrongObjectsMapTable];
    if (!KSGOriginalEffects) KSGOriginalEffects=[NSMapTable weakToStrongObjectsMapTable];
    KSGSeenEffects=[NSMutableSet set];
    KSGSeenBackgrounds=[NSMutableSet set];
    NSMutableSet<UIWindow *> *seen=[NSMutableSet set];
    for (UIWindow *window in frontLayouts.keyEnumerator.allObjects) {
        UIView *layout=[frontLayouts objectForKey:window];
        UIView *plane=[frontPlanes objectForKey:window];
        if (!Visible(plane) || IsSecure(layout,KeyboardImpl(layout)) || PreparingSnapshot(window) ||
            Flag(layout,@selector(isTrackpadMode)) || Flag(KeyboardImpl(layout),@selector(isTrackpadMode)) ||
            Flag(Object(plane,@selector(keyplane)),@selector(isSplit)) || Flag(plane,@selector(isPasscodeStyle))) continue;
        id tree=Object(plane,@selector(keyplane)) ?: Object(layout,@selector(keyplane));
        CGRect keys=plane.bounds;
        if (!tree || Matches(KeyName(tree),@"passcode|password|secure|handwriting|emoji") ||
            keys.size.width<275 || keys.size.width>460 || keys.size.height<125 || keys.size.height>365) continue;
        UIView *host=Ancestor(layout,@"UIInputSetHostView") ?: Ancestor(layout,@"UIKeyboardImpl");
        if (!host || host==window) continue;
        CGRect bounds=KeyboardSurfaceBounds(plane,host);
        if (CGRectIsEmpty(bounds) || CGRectIsNull(bounds)) continue;
        KSGGaussianSurface *surface=[KSGGaussianSurfaces objectForKey:window];
        if (!surface) {
            surface=[[KSGGaussianSurface alloc] initWithFrame:bounds];
            [KSGGaussianSurfaces setObject:surface forKey:window];
            NSLog(@"[KeyboardShell17] gaussian background mode radius=15 configured=%d", surface.ready);
        }
        [seen addObject:window];
        if (!CGRectEqualToRect(surface.frame,bounds)) surface.frame=bounds;
        surface.layer.cornerRadius=30;
        surface.layer.cornerCurve=kCACornerCurveContinuous;
        surface.layer.maskedCorners=kCALayerMinXMinYCorner|kCALayerMaxXMinYCorner;
        if (CGRectGetMaxY(RectInView(host,bounds,window))<CGRectGetMaxY(window.bounds)-10)
            surface.layer.maskedCorners|=kCALayerMinXMaxYCorner|kCALayerMaxXMaxYCorner;
        surface.clipsToBounds=YES;
        surface.backdrop.frame=surface.bounds;
        // Always stay below the host's keyboard content; never add a window-level panel.
        if (surface.superview!=host) { [surface removeFromSuperview]; [host insertSubview:surface atIndex:0]; }
        surface.layer.zPosition=-1;
        // No ancestor-chain clearing. Only known background hosts are handled below.
        for (UIView *v in docks.allObjects)
            if (v.window==window && Visible(v)) KSGClearHost(v);
        for (UIView *v in backdrops.allObjects) {
            if (v.window!=window || !Visible(v) || !NearbyBacking(v,plane,NO)) continue;
            KSGClearHost(v);
            KSGClearHost(ArtworkContentView(v));
            for (UIView *child in Subviews(v,100)) {
                if (![child isKindOfClass:UIVisualEffectView.class]) continue;
                BOOL foreground=NO;
                for (UIView *content in Subviews(child,60)) {
                    if ([content isKindOfClass:UIControl.class] || [content isKindOfClass:UILabel.class] || IsPlane(content)) { foreground=YES; break; }
                }
                if (foreground) continue;
                UIVisualEffectView *effect=(UIVisualEffectView *)child;
                [KSGSeenEffects addObject:effect];
                if (effect.effect) [KSGOriginalEffects setObject:effect.effect forKey:effect];
                effect.effect=nil;
                KSGClearHost(effect.contentView);
            }
        }
    }
    for (UIWindow *window in KSGGaussianSurfaces.keyEnumerator.allObjects) {
        if ([seen containsObject:window]) continue;
        [[KSGGaussianSurfaces objectForKey:window] removeFromSuperview];
        [KSGGaussianSurfaces removeObjectForKey:window];
    }
    for (UIView *host in KSGOriginalBackgrounds.keyEnumerator.allObjects) {
        if ([KSGSeenBackgrounds containsObject:host]) continue;
        if (!host.backgroundColor || CGColorGetAlpha(host.backgroundColor.CGColor)<0.001)
            host.backgroundColor=[KSGOriginalBackgrounds objectForKey:host];
        [KSGOriginalBackgrounds removeObjectForKey:host];
    }
    for (UIVisualEffectView *effect in KSGOriginalEffects.keyEnumerator.allObjects) {
        if ([KSGSeenEffects containsObject:effect]) continue;
        if (!effect.effect) effect.effect=[KSGOriginalEffects objectForKey:effect];
        [KSGOriginalEffects removeObjectForKey:effect];
    }
    KSGSeenEffects=nil;
    KSGSeenBackgrounds=nil;
}
