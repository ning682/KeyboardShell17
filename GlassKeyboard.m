// Glass rim adapted from GlassPlatter, copyright 2025 Vadim Drobinin.
// Apache-2.0; see THIRD_PARTY/GlassPlatter/{LICENSE,NOTICE}.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>

static char KSGOverlayKey;
static NSHashTable<UIView *> *KSGLayouts;
static BOOL KSGQueued;
static BOOL KSGIs(UIView *v, NSString *name) { Class c = NSClassFromString(name); return c && [v isKindOfClass:c]; }
static BOOL KSGVisible(UIView *v) { return v && v.window && !v.hidden && v.alpha > 0.02 && !CGRectIsEmpty(v.bounds); }
static BOOL KSGFlag(id v, SEL s) { return [v respondsToSelector:s] && ((BOOL (*)(id,SEL))objc_msgSend)(v,s); }
static NSArray<UIView *> *KSGDescendants(UIView *root) {
    NSMutableArray *out = [NSMutableArray array], *todo = [NSMutableArray arrayWithObject:root];
    while (todo.count && out.count < 400) { UIView *v = todo.lastObject; [todo removeLastObject]; [out addObject:v]; [todo addObjectsFromArray:v.subviews]; }
    return out;
}

@interface KSGRim : UIView
@property(nonatomic) CGFloat radius;
@property(nonatomic) BOOL dark;
@end
@implementation KSGRim
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) { self.opaque = NO; self.backgroundColor = UIColor.clearColor; self.userInteractionEnabled = NO; self.isAccessibilityElement = NO; self.accessibilityElementsHidden = YES; self.clipsToBounds = NO; self.layer.masksToBounds = NO; self.layer.shadowColor = UIColor.blackColor.CGColor; self.layer.shadowOpacity = 0.012; self.layer.shadowRadius = 2.8; self.layer.shadowOffset = CGSizeMake(0, 8.03); }
    return self;
}
- (void)layoutSubviews { [super layoutSubviews]; self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:self.radius].CGPath; }
- (void)drawRect:(CGRect)rect {
    (void)rect;
    CGContextRef ctx = UIGraphicsGetCurrentContext(); if (!ctx) return;
    CGFloat scale = self.window.screen.scale ?: UIScreen.mainScreen.scale;
    const CGFloat light[] = {43,30,17,6,4,3,2,2,1,1};
    const CGFloat dark[] = {53,38,25,10,8,7,6,5,4,4,3,3,2,2,2,1,1};
    const CGFloat *profile = self.dark ? dark : light; NSUInteger count = self.dark ? 17 : 10;
    // Low-opacity outer dark rim. Rendered in this non-interactive view, never on key images.
    for (NSUInteger i = 0; i < 2; i++) {
        CGFloat d = (CGFloat)i / scale;
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, d, d) cornerRadius:MAX(0,self.radius-d)];
        [[UIColor colorWithWhite:0 alpha:(self.dark ? 0.20 : 0.12) / (i+1)] setStroke]; p.lineWidth = 1.0 / scale; [p stroke];
    }
    // GlassPlatter's pixel glow profile, adapted from capsule to rounded rectangle.
    // Clip to horizontal bands so the effect remains an edge, not a key overlay.
    CGContextSaveGState(ctx);
    CGFloat band = (count + 1) / scale;
    CGContextAddRect(ctx, CGRectMake(0, 0, self.bounds.size.width, band));
    CGContextAddRect(ctx, CGRectMake(0, self.bounds.size.height-band, self.bounds.size.width, band));
    CGContextClip(ctx);
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat d = ((CGFloat)i + 0.5) / scale;
        CGRect b = CGRectInset(self.bounds, d, d); if (CGRectIsEmpty(b)) break;
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:MAX(0,self.radius-d)];
        [[UIColor colorWithWhite:1 alpha:profile[i]/255.0] setStroke]; p.lineWidth = 1.0 / scale; [p stroke];
    }
    CGContextRestoreGState(ctx);
}
@end

static void KSGRemove(UIView *layout) { KSGRim *rim = objc_getAssociatedObject(layout, &KSGOverlayKey); [rim removeFromSuperview]; objc_setAssociatedObject(layout, &KSGOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
static void KSGRefresh(UIView *layout) {
    if (!KSGVisible(layout)) { KSGRemove(layout); return; }
    UIView *impl = layout; while (impl && !KSGIs(impl,@"UIKeyboardImpl")) impl = impl.superview;
    id traits = [impl respondsToSelector:NSSelectorFromString(@"textInputTraits")] ? ((id(*)(id,SEL))objc_msgSend)(impl,NSSelectorFromString(@"textInputTraits")) : nil;
    if (!traits && [impl respondsToSelector:NSSelectorFromString(@"_textInputTraits")]) traits = ((id(*)(id,SEL))objc_msgSend)(impl,NSSelectorFromString(@"_textInputTraits"));
    id name = [layout respondsToSelector:NSSelectorFromString(@"keyboardName")] ? ((id(*)(id,SEL))objc_msgSend)(layout,NSSelectorFromString(@"keyboardName")) : nil;
    BOOL secureName = [name isKindOfClass:NSString.class] && [name rangeOfString:@"passcode|password|secure" options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location != NSNotFound;
    if (KSGFlag(impl,@selector(isSecureTextEntry)) || KSGFlag(traits,@selector(isSecureTextEntry)) || KSGFlag(traits,@selector(isDevicePasscodeEntry)) || secureName || KSGFlag(impl,@selector(isTrackpadMode)) || KSGFlag(layout,@selector(isTrackpadMode))) { KSGRemove(layout); return; }
    UIView *plane = nil; NSArray *nodes = KSGDescendants(layout);
    for (UIView *v in nodes) if (KSGVisible(v) && (KSGIs(v,@"UIKBKeyplaneView") || KSGIs(v,@"TUIKeyplaneView"))) { if (plane) { KSGRemove(layout); return; } plane = v; }
    if (!plane || KSGFlag(plane,@selector(isPasscodeStyle))) { KSGRemove(layout); return; }
    id tree = [plane respondsToSelector:NSSelectorFromString(@"keyplane")] ? ((id(*)(id,SEL))objc_msgSend)(plane,NSSelectorFromString(@"keyplane")) : nil;
    if (KSGFlag(tree,@selector(isSplit))) { KSGRemove(layout); return; }
    UIView *host = layout; CGRect keys = [plane convertRect:plane.bounds toView:host];
    if (CGRectGetWidth(keys) < 210 || CGRectGetHeight(keys) < 80 || CGRectGetWidth(keys) < CGRectGetWidth(host.bounds)*0.6) { KSGRemove(layout); return; }
    CGRect surface = keys; CGFloat top = CGRectGetMinY(keys);
    for (UIView *v in nodes) {
        if (!KSGVisible(v) || !(KSGIs(v,@"TUICandidateView") || KSGIs(v,@"TUICandidateBar") || KSGIs(v,@"UIKeyboardCandidateView") || KSGIs(v,@"UIKeyboardCandidateBar"))) continue;
        CGRect f = [v convertRect:v.bounds toView:host];
        if (CGRectGetWidth(f) >= CGRectGetWidth(keys)*0.6 && CGRectGetHeight(f) <= 100 && CGRectGetMinY(f) >= CGRectGetMinY(keys)-100 && CGRectGetMaxY(f) >= CGRectGetMinY(keys)-24 && CGRectGetMinY(f) <= CGRectGetMinY(keys)+8) top = MIN(top,CGRectGetMinY(f));
    }
    surface.origin.y = top; surface.size.height = CGRectGetMaxY(keys)-top;
    if (!CGRectContainsRect(CGRectInset(host.bounds,-2,-2),surface)) { KSGRemove(layout); return; }
    KSGRim *rim = objc_getAssociatedObject(layout,&KSGOverlayKey);
    if (!rim) { rim = [[KSGRim alloc] initWithFrame:surface]; objc_setAssociatedObject(layout,&KSGOverlayKey,rim,OBJC_ASSOCIATION_RETAIN_NONATOMIC); [host addSubview:rim]; rim.layer.zPosition = 95; }
    BOOL dark = layout.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    if (!CGRectEqualToRect(rim.frame,surface) || rim.dark != dark || rim.radius != 30) { rim.frame = surface; rim.radius = 30; rim.dark = dark; [rim setNeedsLayout]; [rim setNeedsDisplay]; }
}
static void KSGQueue(void) {
    if (KSGQueued) return; KSGQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ KSGQueued = NO; for (UIView *v in KSGLayouts.allObjects) KSGRefresh(v); });
}
static void KSGHook(NSString *name, SEL selector) {
    Class cls = NSClassFromString(name); Method m = class_getInstanceMethod(cls,selector); if (!m || method_getNumberOfArguments(m) != 2) return;
    char ret[8] = {0}; method_getReturnType(m,ret,sizeof(ret)); if (ret[0] != 'v') return;
    IMP original = method_getImplementation(m);
    IMP replacement = imp_implementationWithBlock(^(UIView *v){ ((void(*)(id,SEL))original)(v,selector); if (!NSThread.isMainThread) return; if (KSGIs(v,@"UIKeyboardLayoutStar")) [KSGLayouts addObject:v]; KSGQueue(); });
    const char *types = method_getTypeEncoding(m); if (!class_addMethod(cls,selector,replacement,types)) class_replaceMethod(cls,selector,replacement,types);
}
__attribute__((constructor)) static void KSGStart(void) {
    @autoreleasepool { KSGLayouts = [NSHashTable weakObjectsHashTable];
        for (NSString *name in @[@"UIKeyboardLayoutStar",@"UIKBKeyplaneView",@"TUIKeyplaneView",@"TUICandidateView",@"TUICandidateBar",@"UIKeyboardCandidateView",@"UIKeyboardCandidateBar"]) {
            KSGHook(name,@selector(layoutSubviews)); KSGHook(name,@selector(didMoveToWindow));
        }
    }
}
