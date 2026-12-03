#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

const KSKPalette Light = {0xE1E2E6, 0xFFFFFF, 0x000000, 0x606A77, 0xE5E5E7, 0x0078F8, 0x1260BE, 0xC9CBD2, 0x565A62};
const KSKPalette Dark = {0x26272B, 0x45474D, 0xF5F8FC, 0xDCDFE5, 0x5B5C60, 0x266DC7, 0x175EA8, 0x535862, 0xBEC1C9};
const NSInteger ArtTag = 17110270;

@implementation KSKKeyboardCanvas
@end

@interface KSKBacking : NSObject
@property (nonatomic, strong) UIView *surface;
@property (nonatomic) uint32_t rgb;
@property (nonatomic, strong) NSMapTable<UIView *, NSNumber *> *faded;
@end
@implementation KSKBacking
- (void)dealloc {
    for (UIView *view in _faded.keyEnumerator)
        if (view.alpha == 0) view.alpha = [[_faded objectForKey:view] doubleValue];
    [_surface removeFromSuperview];
}
@end

static const CGFloat KeyboardOuterRadius = 30.0;

@interface KSKKeyboardOutline : NSObject
@property (nonatomic, weak) CALayer *layer;
@property (nonatomic) CGFloat originalRadius;
@property (nonatomic) CACornerMask originalCorners, appliedCorners;
@property (nonatomic) BOOL originalClipping;
@property (nonatomic, copy) CALayerCornerCurve originalCurve;
@end
@implementation KSKKeyboardOutline
- (void)dealloc {
    CALayer *layer = _layer;
    if (!layer) return;
    if (layer.cornerRadius == KeyboardOuterRadius) layer.cornerRadius = _originalRadius;
    if (layer.maskedCorners == _appliedCorners) layer.maskedCorners = _originalCorners;
    if (layer.masksToBounds) layer.masksToBounds = _originalClipping;
    if (_originalCurve && [layer.cornerCurve isEqual:kCACornerCurveContinuous]) layer.cornerCurve = _originalCurve;
}
@end

@implementation KSKSurfaceTint
- (void)dealloc {
    UIView *view = _view;
    if (view && [view.backgroundColor isEqual:_appliedColor]) view.backgroundColor = _originalColor;
}
@end

static char backingAssociation, nativeTintAssociation, keyboardCanvasAssociation, maskAssociation;
static char keyboardOutlineAssociation;

static NSHashTable<UIView *> *tintedNativeSurfaces;
static NSHashTable<UIView *> *paintedBackings;
static NSHashTable<UIView *> *roundedKeyboardHosts;

id Object(id target, SEL selector) {
    if (![target respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, selector);
}

id ObjectField(id target, const char *name) {
    if (!target) return nil;
    Ivar field = class_getInstanceVariable([target class], name);
    const char *type = field ? ivar_getTypeEncoding(field) : NULL;
    return type && *type == '@' ? object_getIvar(target, field) : nil;
}

BOOL Flag(id target, SEL selector) {
    return [target respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(target, selector);
}

NSInteger Integer(id target, SEL selector, NSInteger fallback) {
    Method method = class_getInstanceMethod([target class], selector);
    char type[16] = {0};
    if (!method) return fallback;
    method_getReturnType(method, type, sizeof(type));
    if (!strcmp(type, @encode(int))) return ((int (*)(id, SEL))objc_msgSend)(target, selector);
    if (!strcmp(type, @encode(NSInteger))) return ((NSInteger (*)(id, SEL))objc_msgSend)(target, selector);
    return fallback;
}

CGRect KeyRect(id target, SEL selector) {
    if (![target respondsToSelector:selector]) return CGRectNull;
    return ((CGRect (*)(id, SEL))objc_msgSend)(target, selector);
}

NSString *String(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

NSString *Name(id object) {
    return object ? NSStringFromClass([object class]) : @"";
}

BOOL Matches(NSString *text, NSString *pattern) {
    return [text rangeOfString:pattern options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound;
}

BOOL Instance(id object, NSString *type) {
    Class cls = NSClassFromString(type);
    return cls && [object isKindOfClass:cls];
}

BOOL IsPlane(UIView *view) {
    return Instance(view, @"UIKBKeyplaneView") || Instance(view, @"TUIKeyplaneView");
}

UIView *Ancestor(UIView *view, NSString *type) {
    for (UIView *node = view; node; node = node.superview)
        if (Instance(node, type)) return node;
    return nil;
}

BOOL Visible(UIView *view) {
    if (![view isKindOfClass:UIView.class] || !view.window) return NO;
    for (UIView *node = view; node; node = node.superview) {
        if (node.hidden || node.alpha <= 0.02) return NO;
    }
    return YES;
}

NSArray<UIView *> *Subviews(UIView *root, NSUInteger limit) {
    if (!root) return @[];
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:root];
    for (NSUInteger index = 0; index < views.count && views.count < limit; index++) {
        for (UIView *child in views[index].subviews) {
            if (child.tag == ArtTag || child.hidden) continue;
            [views addObject:child];
            if (views.count == limit) break;
        }
    }
    return views;
}

BOOL IsBackdrop(UIView *view) {
    return Instance(view, @"UIKBInputBackdropView") ||
        Matches(Name(view), @"^_?UIKBInputBackdropView(Accessibility)?$");
}

KSKPalette Palette(UIView *plane) {
    id config = Object(plane, @selector(renderConfig));
    BOOL dark = [config respondsToSelector:@selector(lightKeyboard)] ?
        !Flag(config, @selector(lightKeyboard)) : plane.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    return dark ? Dark : Light;
}

UIColor *Color(uint32_t hex, CGFloat alpha) {
    return [UIColor colorWithRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0
                            blue:(hex & 255) / 255.0 alpha:alpha];
}

UIView *Artwork(CGRect frame) {
    UIView *view = [[UIView alloc] initWithFrame:frame];
    view.userInteractionEnabled = NO;
    view.isAccessibilityElement = NO;
    view.accessibilityElementsHidden = YES;
    view.tag = ArtTag;
    return view;
}

UIView *ArtworkContentView(UIView *host) {
    return [host isKindOfClass:UIVisualEffectView.class] ? ((UIVisualEffectView *)host).contentView : host;
}

void PaintCap(UIView *view, uint32_t fill) {
    view.backgroundColor = Color(fill, 1);
    view.layer.cornerRadius = 8.5;
    view.layer.cornerCurve = kCACornerCurveContinuous;
}

void Label(UIView *parent, CGRect rect, NSString *text, uint32_t ink, CGFloat size,
                  NSTextAlignment alignment, CGFloat opacity) {
    UILabel *label = [[UILabel alloc] initWithFrame:rect];
    label.text = text;
    label.textColor = Color(ink, opacity);
    label.font = [UIFont systemFontOfSize:size weight:0.23];
    label.textAlignment = alignment;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.6;
    [parent addSubview:label];
}

UIImage *Symbol(NSString *name, CGFloat size) {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:size
                                                                                         weight:UIImageSymbolWeightMedium];
    UIImage *image = [UIImage systemImageNamed:name withConfiguration:config] ?: [UIImage systemImageNamed:name];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static void TintSurface(NSMapTable<UIView *, KSKSurfaceTint *> *tints, UIView *target, UIColor *color) {
    KSKSurfaceTint *entry = [tints objectForKey:target];
    if (!entry) {
        entry = [KSKSurfaceTint new];
        entry.view = target;
        entry.originalColor = target.backgroundColor;
        [tints setObject:entry forKey:target];
    } else if (![target.backgroundColor isEqual:entry.appliedColor]) {
        entry.originalColor = target.backgroundColor;
    }
    entry.appliedColor = color;
    if (![target.backgroundColor isEqual:color]) target.backgroundColor = color;
}

static BOOL IsNativeBackground(UIView *view) {
    return [view isKindOfClass:UIVisualEffectView.class] ||
        Matches(Name(view), @"Background|Backdrop|BlurView|FillView");
}

BOOL TintNativeBackground(UIView *root, KSKPalette palette, BOOL includeRoot) {
    if (!Visible(root)) return NO;
    NSMapTable<UIView *, KSKSurfaceTint *> *tints = objc_getAssociatedObject(root, &nativeTintAssociation);
    if (!tints) {
        tints = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(root, &nativeTintAssociation, tints, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tintedNativeSurfaces addObject:root];
    }
    UIColor *color = KSGKeyboardBackground(root.window, palette);
    NSMutableSet<UIView *> *targets = [NSMutableSet set];
    if (includeRoot) [targets addObject:root];
    for (UIView *view in root.subviews) {
        if (view.tag == ArtTag || view.hidden || !IsNativeBackground(view) ||
            [view isKindOfClass:UIControl.class] || CGRectIsEmpty(view.bounds)) continue;
        BOOL hasContent = NO;
        for (UIView *child in Subviews(view, 24)) {
            if (child != view && ([child isKindOfClass:UILabel.class] || [child isKindOfClass:UIControl.class])) {
                hasContent = YES;
                break;
            }
        }
        if (hasContent) continue;
        if ([view isKindOfClass:UIVisualEffectView.class]) {
            UIView *content = ((UIVisualEffectView *)view).contentView;
            if (content) [targets addObject:content];
        } else if (view.backgroundColor && CGColorGetAlpha(view.backgroundColor.CGColor) > 0.1) {
            [targets addObject:view];
        }
    }
    for (UIView *view in tints.keyEnumerator.allObjects) {
        if (![targets containsObject:view]) [tints removeObjectForKey:view];
    }
    for (UIView *view in targets) TintSurface(tints, view, color);
    return targets.count > 0;
}

void ClearNativeBackground(UIView *root) {
    if (!root) return;
    objc_setAssociatedObject(root, &nativeTintAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [tintedNativeSurfaces removeObject:root];
}

static BOOL DecorativeBackdrop(UIView *child, UIView *host, CGRect coverage) {
    if (IsBackdrop(child) && !IsBackdrop(host)) return NO;
    BOOL named = IsCandidateBackdrop(child) || Instance(child, @"UIKBBackdropView") || Matches(Name(child),
        @"^_?(UIKB(Input)?(Backdrop|VisualEffect)View|UIVisualEffectBackdropView|UIKeyboardDockBackgroundView)(Accessibility)?$");
    if (!named && ![child isKindOfClass:UIVisualEffectView.class]) return NO;
    CGRect bounds = host.bounds;
    CGRect frame = [child convertRect:child.bounds toView:host];
    if (CGRectGetWidth(frame) < CGRectGetWidth(bounds) * 0.75 || CGRectGetHeight(frame) < CGRectGetHeight(bounds) * 0.5)
        return NO;
    if (!CGRectContainsRect(CGRectInset(coverage, -2, -2), frame)) return NO;
    for (UIView *view in Subviews(child, 120)) {
        if (view != child && (IsPlane(view) || IsDictationWaveform(view) || [view isKindOfClass:UIControl.class] ||
            [view isKindOfClass:UILabel.class] ||
            Matches(Name(view), @"Candidate|KeyboardDock|KeyboardImpl|Handwriting|KeyboardMenu|Dictation|Waveform"))) return NO;
    }
    return YES;
}

static void RemoveBacking(UIView *host) {
    KSKBacking *art = objc_getAssociatedObject(host, &backingAssociation);
    if (!art) return;
    for (UIView *view in art.faded.keyEnumerator) {
        if (view.alpha == 0) view.alpha = [[art.faded objectForKey:view] doubleValue];
    }
    [art.surface removeFromSuperview];
    objc_setAssociatedObject(host, &backingAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [paintedBackings removeObject:host];
}

static UIView *PaintBackingInRect(UIView *host, CGRect frame, KSKPalette palette, NSMutableSet<UIView *> *seen) {
    if (!Visible(host) || CGRectIsEmpty(frame)) return nil;
    [seen addObject:host];
    KSKBacking *art = objc_getAssociatedObject(host, &backingAssociation);
    if (!art) {
        art = [KSKBacking new];
        art.surface = Artwork(frame);
        art.faded = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(host, &backingAssociation, art, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [paintedBackings addObject:host];
        NSLog(@"[KeyboardShell17] 0.9.8 backing %@", Name(host));
    }
    if (!CGRectEqualToRect(art.surface.frame, frame)) art.surface.frame = frame;
    if (art.rgb != palette.base || ![art.surface.backgroundColor isEqual:KSGKeyboardBackground(host.window, palette)]) {
        art.rgb = palette.base;
        art.surface.backgroundColor = KSGKeyboardBackground(host.window, palette);
    }
    if (IsCandidateBackdrop(host)) {
        BOOL fillOnly = YES;
        for (UIView *view in Subviews(host, 120)) {
            if (view != host && ([view isKindOfClass:UILabel.class] || [view isKindOfClass:UIControl.class] ||
                [view isKindOfClass:UICollectionView.class])) { fillOnly = NO; break; }
        }
        art.surface.layer.zPosition = fillOnly ? 3 : 0;
    }
    if (art.surface.superview != host) [host insertSubview:art.surface atIndex:0];

    NSArray<UIView *> *children = host.subviews;
    for (UIView *view in art.faded.keyEnumerator.allObjects) {
        if (![children containsObject:view] || !DecorativeBackdrop(view, host, frame)) {
            if (view.alpha == 0) view.alpha = [[art.faded objectForKey:view] doubleValue];
            [art.faded removeObjectForKey:view];
        }
    }
    for (UIView *child in children) {
        if (child.tag == ArtTag || !DecorativeBackdrop(child, host, frame) || child.alpha == 0) continue;
        [art.faded setObject:@(child.alpha) forKey:child];
        child.alpha = 0;
    }
    return art.surface;
}

void PaintBacking(UIView *host, KSKPalette palette, NSMutableSet<UIView *> *seen) {
    host = ArtworkContentView(host);
    PaintBackingInRect(host, host.bounds, palette, seen);
}

BOOL CanMask(UIView *view) {
    return !view.layer.mask || view.layer.mask == objc_getAssociatedObject(view, &maskAssociation);
}

void HideArtwork(UIView *view, BOOL hide) {
    if (!view) return;
    CALayer *owned = objc_getAssociatedObject(view, &maskAssociation);
    if (hide) {
        if (!CanMask(view)) return;
        if (!owned) {
            owned = [CALayer layer];
            owned.opacity = 0;
            objc_setAssociatedObject(view, &maskAssociation, owned, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (view.layer.mask != owned) view.layer.mask = owned;
    } else if (owned) {
        if (view.layer.mask == owned) view.layer.mask = nil;
        objc_setAssociatedObject(view, &maskAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

BOOL IsInFront(UIView *view, UIView *other) {
    if (!other) return YES;
    for (UIView *a = view; a.superview; a = a.superview) {
        for (UIView *b = other; b.superview; b = b.superview) {
            if (a == b || a.superview != b.superview) continue;
            if (a.layer.zPosition != b.layer.zPosition) return a.layer.zPosition > b.layer.zPosition;
            NSArray<UIView *> *siblings = a.superview.subviews;
            return [siblings indexOfObjectIdenticalTo:a] > [siblings indexOfObjectIdenticalTo:b];
        }
    }
    return [view isDescendantOfView:other];
}

BOOL NearbyBacking(UIView *backing, UIView *anchor, BOOL candidate) {
    if (!Visible(backing) || CGRectGetWidth(backing.bounds) < 210) return NO;
    if (backing.window != anchor.window) {
        return !candidate && fabs(CGRectGetWidth(backing.bounds) - CGRectGetWidth(anchor.bounds)) < 35;
    }
    CGRect frame = [backing convertRect:backing.bounds toView:anchor];
    CGRect keys = anchor.bounds;
    CGRect overlap = CGRectIntersection(CGRectInset(keys, 0, -150), frame);
    if (CGRectIsEmpty(overlap) || CGRectGetWidth(overlap) < CGRectGetWidth(keys) * 0.67) return NO;
    if (candidate) {
        return CGRectGetMaxY(frame) >= CGRectGetMinY(keys) - 24 &&
            CGRectGetMinY(frame) <= CGRectGetMinY(keys) + 8;
    }
    return CGRectGetHeight(frame) >= 100 && CGRectGetHeight(frame) <= 460;
}

BOOL RelatedKeyboardWindows(UIWindow *keyboard, UIWindow *artwork) {
    if (!keyboard || !artwork) return NO;
    if (keyboard == artwork) return YES;
    if (states.count != 1 || keyboard.screen != artwork.screen) return NO;
    return !keyboard.windowScene || !artwork.windowScene || keyboard.windowScene == artwork.windowScene;
}

BOOL SharesKeyboardScene(UIWindow *first, UIWindow *second) {
    if (RelatedKeyboardWindows(first, second)) return YES;
    return first && second && first.screen == second.screen && first.windowScene &&
        first.windowScene == second.windowScene;
}

UIWindow *ArtworkWindow(UIView *view) {
    return [view isKindOfClass:UIWindow.class] ? (UIWindow *)view : view.window;
}

UIView *CanvasForWindow(UIWindow *window) {
    if (!window || CGRectIsEmpty(window.bounds)) return nil;
    KSKKeyboardCanvas *canvas = objc_getAssociatedObject(window, &keyboardCanvasAssociation);
    if (!canvas) {
        canvas = [[KSKKeyboardCanvas alloc] initWithFrame:window.bounds];
        canvas.userInteractionEnabled = NO;
        canvas.isAccessibilityElement = NO;
        canvas.accessibilityElementsHidden = YES;
        canvas.clipsToBounds = NO;
        canvas.tag = ArtTag;
        canvas.layer.zPosition = 95;
        objc_setAssociatedObject(window, &keyboardCanvasAssociation, canvas, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (canvas.superview != window) [window addSubview:canvas];
    if (!CGRectEqualToRect(canvas.frame, window.bounds)) canvas.frame = window.bounds;
    return canvas;
}

CGRect RectInView(UIView *source, CGRect rect, UIView *target) {
    if (!source || !target || CGRectIsNull(rect)) return CGRectNull;
    if (source == target) return rect;
    UIWindow *from = ArtworkWindow(source), *to = ArtworkWindow(target);
    if (!from || !to || from.screen != to.screen) return CGRectNull;
    CGRect result = source == from ? rect : [source convertRect:rect toView:from];
    if (from != to) result = [from convertRect:result toWindow:to];
    return target == to ? result : [to convertRect:result toView:target];
}

static BOOL FitsKeyboardViewport(CGRect host, CGRect keys) {
    if (CGRectIsEmpty(host) || CGRectIsEmpty(keys)) return NO;
    return fabs(CGRectGetWidth(host) - CGRectGetWidth(keys)) <= 36 &&
        CGRectGetHeight(host) <= CGRectGetHeight(keys) + 195 &&
        CGRectContainsRect(CGRectInset(host, -3, -3), keys);
}

CGRect KeyboardSurfaceBounds(UIView *plane, UIView *target) {
    CGRect keys = RectInView(plane, plane.bounds, target);
    if (CGRectIsEmpty(keys)) return CGRectNull;
    CGRect candidate = CompactCandidateBounds(plane, target);
    CGFloat top = CGRectIsEmpty(candidate) ? CGRectGetMinY(keys) : MIN(CGRectGetMinY(keys), CGRectGetMinY(candidate));
    CGFloat bottom = CGRectGetMaxY(keys);
    for (UIView *dock in docks.allObjects) {
        if (!Visible(dock) || !SharesKeyboardScene(plane.window, dock.window)) continue;
        CGRect dockFrame = RectInView(dock, dock.bounds, target);
        if (CGRectIsEmpty(dockFrame) || fabs(CGRectGetMidX(dockFrame) - CGRectGetMidX(keys)) > 24 ||
            CGRectGetMinY(dockFrame) < CGRectGetMaxY(keys) - 12 ||
            CGRectGetMinY(dockFrame) > CGRectGetMaxY(keys) + 55 || CGRectGetHeight(dockFrame) > 100) continue;
        bottom = MAX(bottom, CGRectGetMaxY(dockFrame));
    }
    for (UIView *backdrop in backdrops.allObjects) {
        if (!Visible(backdrop) || !SharesKeyboardScene(plane.window, backdrop.window)) continue;
        CGRect frame = RectInView(backdrop, backdrop.bounds, target);
        if (!FitsKeyboardViewport(frame, keys) || CGRectGetMaxY(frame) > CGRectGetMaxY(keys) + 138) continue;
        bottom = MAX(bottom, CGRectGetMaxY(frame));
    }
    return CGRectMake(CGRectGetMinX(keys), top, CGRectGetWidth(keys), bottom - top);
}

static CACornerMask KeyboardCornersForFrame(CGRect frame, CGRect screen) {
    CACornerMask top = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    if (CGRectGetMaxY(frame) >= CGRectGetMaxY(screen) - 10) return top;
    return top | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
}

static void SetKeyboardOutline(CALayer *layer, CACornerMask corners) {
    if (layer.cornerRadius != KeyboardOuterRadius) layer.cornerRadius = KeyboardOuterRadius;
    if (layer.maskedCorners != corners) layer.maskedCorners = corners;
    if (![layer.cornerCurve isEqual:kCACornerCurveContinuous]) layer.cornerCurve = kCACornerCurveContinuous;
    if (!layer.masksToBounds) layer.masksToBounds = YES;
}

static CGRect KeyboardBackdropFrame(CGRect backing, CGRect keyboard) {
    if (CGRectIsEmpty(backing) || CGRectIsEmpty(keyboard)) return CGRectNull;
    return CGRectIntersection(backing, keyboard);
}

void PaintKeyboardBackdrop(UIView *backdrop, KSKThemeState *state, NSMutableSet<UIView *> *seen) {
    if (!Current(state) || !NearbyBacking(backdrop, state.plane, NO) ||
        !SharesKeyboardScene(state.plane.window, backdrop.window)) return;
    UIView *host = ArtworkContentView(backdrop);
    CGRect keyboard = KeyboardSurfaceBounds(state.plane, host);
    CGRect frame = KeyboardBackdropFrame(host.bounds, keyboard);
    UIView *surface = PaintBackingInRect(host, frame, state.palette, seen);
    UIWindow *window = surface.window;
    if (!window) return;
    if (fabs(CGRectGetMinY(frame) - CGRectGetMinY(keyboard)) > 2) {
        surface.layer.cornerRadius = 0;
        return;
    }
    CGRect screenFrame = [window convertRect:RectInView(surface, surface.bounds, window) toWindow:nil];
    SetKeyboardOutline(surface.layer, KeyboardCornersForFrame(screenFrame, window.screen.bounds));
}

static UIView *KeyboardOutlineHost(UIView *plane) {
    for (UIView *backdrop in backdrops.allObjects) {
        if (backdrop.window != plane.window || !Visible(backdrop)) continue;
        CGRect keys = RectInView(plane, plane.bounds, backdrop);
        if (!FitsKeyboardViewport(backdrop.bounds, keys)) continue;
        CGRect keyboard = KeyboardSurfaceBounds(plane, backdrop);
        if (fabs(CGRectGetMinY(backdrop.bounds) - CGRectGetMinY(keyboard)) <= 2 &&
            CGRectGetMaxY(backdrop.bounds) <= CGRectGetMaxY(keyboard) + 2) return backdrop;
    }
    return nil;
}

void RefreshKeyboardOutlines(void) {
    NSMutableSet<UIView *> *seen = [NSMutableSet set];
    for (KSKThemeState *state in states.objectEnumerator.allObjects) {
        UIWindow *window = state.plane.window;
        if (!Current(state) || !window || PreparingSnapshot(window) ||
            IsSecure(state.layout, state.keyboardImpl)) continue;
        UIView *host = KeyboardOutlineHost(state.plane);
        if (!Visible(host)) continue;
        CGRect frame = [window convertRect:RectInView(host, host.bounds, window) toWindow:nil];
        if (CGRectIsEmpty(frame)) continue;
        [seen addObject:host];
        CALayer *layer = host.layer;
        CACornerMask corners = KeyboardCornersForFrame(frame, window.screen.bounds);
        KSKKeyboardOutline *outline = objc_getAssociatedObject(host, &keyboardOutlineAssociation);
        if (!outline) {
            outline = [KSKKeyboardOutline new];
            outline.layer = layer;
            outline.originalRadius = layer.cornerRadius;
            outline.originalCorners = layer.maskedCorners;
            outline.originalCurve = layer.cornerCurve;
            outline.originalClipping = layer.masksToBounds;
            objc_setAssociatedObject(host, &keyboardOutlineAssociation, outline, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [roundedKeyboardHosts addObject:host];
        } else {
            if (layer.cornerRadius != KeyboardOuterRadius) outline.originalRadius = layer.cornerRadius;
            if (layer.maskedCorners != outline.appliedCorners) outline.originalCorners = layer.maskedCorners;
            if (![layer.cornerCurve isEqual:kCACornerCurveContinuous]) outline.originalCurve = layer.cornerCurve;
            if (!layer.masksToBounds) outline.originalClipping = NO;
        }
        outline.appliedCorners = corners;
        SetKeyboardOutline(layer, corners);
    }
    for (UIView *host in roundedKeyboardHosts.allObjects) {
        if ([seen containsObject:host] || PreparingSnapshot(host.window)) continue;
        objc_setAssociatedObject(host, &keyboardOutlineAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [roundedKeyboardHosts removeObject:host];
    }
}

void RoundKeyboardSnapshot(UIView *surface, UIWindow *window) {
    CGRect screenFrame = [window convertRect:surface.frame toWindow:nil];
    SetKeyboardOutline(surface.layer, KeyboardCornersForFrame(screenFrame, window.screen.bounds));
}

void InitializeKeyboardViews(void) {
    tintedNativeSurfaces = [NSHashTable weakObjectsHashTable];
    paintedBackings = [NSHashTable weakObjectsHashTable];
    roundedKeyboardHosts = [NSHashTable weakObjectsHashTable];
}

void PruneKeyboardViews(NSSet<UIView *> *seenBackings) {
    for (UIView *host in paintedBackings.allObjects) {
        if (![seenBackings containsObject:host] && !PreparingSnapshot(host.window) &&
            CACurrentMediaTime() >= foregroundRebuildUntil) RemoveBacking(host);
    }
    for (UIView *view in tintedNativeSurfaces.allObjects) {
        if (!Visible(view) && !PreparingSnapshot(view.window)) ClearNativeBackground(view);
    }
}
