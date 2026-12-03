#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static void NoteMicTap(UIView *button);

@interface KSKMicActionObserver : NSObject
- (void)micTapped:(UIControl *)button;
@end

@interface KSKDockArtwork : NSObject
@property (nonatomic, weak) UIImageView *original;
@property (nonatomic) CGFloat originalAlpha;
@property (nonatomic, strong) UIImageView *glyph;
@property (nonatomic, strong) UIView *micSurface;
@property (nonatomic, strong) UIView *micDisc;
@property (nonatomic, strong) KSKMicActionObserver *micObserver;
@property (nonatomic) KSKRole role;
@end
@implementation KSKDockArtwork
- (void)dealloc { [_micSurface removeFromSuperview]; }
@end

@interface KSKDictationSignal : NSObject
@property (nonatomic, weak) UIView *button;
@property (nonatomic) CFTimeInterval lastTap;
@property (nonatomic) CFTimeInterval pendingUntil;
@property (nonatomic) BOOL recording;
@end
@implementation KSKDictationSignal
@end

static NSMapTable<UIWindow *, KSKDictationSignal *> *dictationSignals;

static BOOL IsDictationIndicator(UIView *view) {
    return Instance(view, @"TUIDictationAccessory") || Instance(view, @"UIKeyboardDictationStarkDoneButton") ||
        Matches(Name(view), @"^_?TUIDictation(Accessory|Indicator)View(Accessibility)?$");
}

BOOL IsDictationWaveform(UIView *view) {
    return Instance(view, @"WTDotScopeView") ||
        Matches(Name(view), @"(?i)waveform|levelmeter|dictation(animation|wave)");
}

static char dockAssociation, dockHighlightAssociation, micHighlightAssociation;

static NSHashTable<UIView *> *dictationIndicators;
static NSHashTable<UIView *> *floatingMicButtons;
static NSHashTable<UIView *> *renderingNativeArt;

static UIImage *NativeArtworkImage(UIView *view) {
    if (!view.window || CGRectIsEmpty(view.bounds) || [renderingNativeArt containsObject:view]) return nil;
    CGSize size = view.bounds.size;
    if (size.width > 120 || size.height > 125) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = MIN(3, MAX(1, view.window.screen.scale));
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    [renderingNativeArt addObject:view];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextTranslateCTM(context.CGContext, -view.bounds.origin.x, -view.bounds.origin.y);
        [view.layer renderInContext:context.CGContext];
    }];
    [renderingNativeArt removeObject:view];
    return image;
}

static KSKRole DockRole(UIView *button, id item) {
    NSString *metadata = [@[String(Object(item, @selector(identifier))), String(Object(item, @selector(imageName))),
                            String(button.accessibilityIdentifier), String(button.accessibilityLabel)]
                           componentsJoinedByString:@" "];
    if (Matches(metadata, @"dictat|microphone|voiceinput|听写|語音輸入|语音输入|話筒|话筒")) return KSKMic;
    if (Matches(metadata, @"emoji|smiley|表情")) return KSKEmoji;
    if (Matches(metadata, @"globe|international|switchkeyboard|next keyboard|input.?mode|切换键盘|切換鍵盤|下一个键盘|地球")) return KSKGlobe;
    if (Matches(metadata, @"dismiss|hide keyboard|关闭键盘|隐藏键盘")) return KSKOther;
    return KSKControl;
}

@implementation KSKMicActionObserver
- (void)micTapped:(UIControl *)button {
    NoteMicTap(button);
}
@end

static void ClearMicRing(UIView *button, KSKDockArtwork *art) {
    if (!art.micSurface) return;
    HideArtwork(button, NO);
    [art.micSurface removeFromSuperview];
    art.micSurface = nil;
    art.micDisc = nil;
    [floatingMicButtons removeObject:button];
}

static BOOL ContrastBackdrop(UIColor *native, KSKPalette palette) {
    CGFloat red, green, blue, alpha;
    if (![native getRed:&red green:&green blue:&blue alpha:&alpha] || alpha < 0.55) return NO;
    CGFloat baseRed = ((palette.base >> 16) & 255) / 255.0;
    return MAX(red, MAX(green, blue)) - MIN(red, MIN(green, blue)) < 0.24 &&
        fabs((red + green + blue) / 3.0 - baseRed) > 0.18;
}

static BOOL NativeMicHasDisc(UIView *button, KSKPalette palette) {
    UIImage *image = NativeArtworkImage(button);
    CGImageRef original = image.CGImage;
    if (!original) return NO;
    uint8_t pixels[24 * 24 * 4] = {0};
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    if (!colorSpace) return NO;
    CGContextRef context = CGBitmapContextCreate(pixels, 24, 24, 8, 24 * 4, colorSpace,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    if (!context) return NO;
    CGContextDrawImage(context, CGRectMake(0, 0, 24, 24), original);
    CGContextRelease(context);

    NSUInteger solid = 0;
    for (NSUInteger y = 8; y <= 16; y += 4) {
        for (NSUInteger x = 6; x <= 18; x += 12) {
            const uint8_t *pixel = pixels + (y * 24 + x) * 4;
            if (pixel[3] < 170) continue;
            CGFloat average = (pixel[0] + pixel[1] + pixel[2]) / (3.0 * pixel[3]);
            CGFloat spread = (MAX(pixel[0], MAX(pixel[1], pixel[2])) -
                MIN(pixel[0], MIN(pixel[1], pixel[2]))) / (CGFloat)pixel[3];
            CGFloat base = ((palette.base >> 16) & 255) / 255.0;
            if (spread < 0.20 && average > 0.14 && fabs(average - base) > 0.16) solid++;
        }
    }
    return solid >= 4;
}

static KSKDictationSignal *DictationSignal(UIWindow *window, BOOL create) {
    if (!window) return nil;
    KSKDictationSignal *signal = [dictationSignals objectForKey:window];
    if (!signal && create) {
        signal = [KSKDictationSignal new];
        [dictationSignals setObject:signal forKey:window];
    }
    return signal;
}

static void RefreshMicAfterTap(void) {
    RefreshImmediately();
    for (NSNumber *seconds in @[@0.06, @0.20, @0.55, @0.95]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ QueueRefresh(); });
    }
}

static void NoteMicTap(UIView *button) {
    KSKDictationSignal *signal = DictationSignal(button.window, YES);
    if (!signal) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (signal.lastTap > 0 && now - signal.lastTap < 0.22) return;
    KSKDockArtwork *art = objc_getAssociatedObject(button, &dockAssociation);
    BOOL ending = signal.recording || (signal.lastTap > 0 && art.micSurface != nil);
    signal.button = button;
    signal.lastTap = now;
    signal.pendingUntil = ending ? 0 : now + 0.90;
    if (ending) signal.recording = NO;
    NSLog(@"[KeyboardShell17] 0.9.8 dictation button %@", ending ? @"stop" : @"start");
    RefreshMicAfterTap();
}

void NoteDictationStatus(id owner, BOOL started) {
    id source = Object(owner, @selector(window));
    UIWindow *window = [source isKindOfClass:UIWindow.class] ? source : nil;
    UIWindow *selected = nil;
    for (UIView *dock in docks.allObjects) {
        if (!Visible(dock)) continue;
        if (dock.window == window) { selected = dock.window; break; }
        if (window && !RelatedKeyboardWindows(window, dock.window)) continue;
        if (selected && selected != dock.window) return;
        selected = dock.window;
    }
    KSKDictationSignal *signal = DictationSignal(selected, started);
    if (!signal) return;
    signal.recording = started;
    signal.pendingUntil = 0;
    RefreshImmediately();
    QueueRefresh();
    if (!started) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ QueueRefresh(); });
    }
}

static BOOL DictationEngaged(UIView *button, UIView *dock, id item, KSKPalette palette) {
    if (Flag(button, @selector(isSelected)) || Flag(button, @selector(isHighlighted))) return YES;
    UIView *impl = Ancestor(dock, @"UIKeyboardImpl") ?: Object(NSClassFromString(@"UIKeyboardImpl"), @selector(activeInstance));
    if (Flag(impl, @selector(isDictationActive)) || Flag(impl, @selector(isDictating)) ||
        Flag(impl, @selector(isDictationRunning)) || Flag(dock, @selector(isDictationActive))) return YES;
    NSString *state = [@[String(Object(item, @selector(identifier))), String(button.accessibilityLabel),
                         String(button.accessibilityIdentifier)] componentsJoinedByString:@" "];
    if (Matches(state, @"(stop|end).{0,12}dictat|dictat.{0,12}(active|recording|stop)|停止听写|结束听写|停止聽寫|結束聽寫")) return YES;
    for (UIView *indicator in dictationIndicators.allObjects) {
        if (Visible(indicator) && CGRectGetWidth(indicator.bounds) > 8 && CGRectGetHeight(indicator.bounds) > 8 &&
            (indicator.window == button.window ||
            (indicator.window.windowScene && indicator.window.windowScene == button.window.windowScene) ||
            (docks.count == 1 && !indicator.window.windowScene))) return YES;
    }
    KSKDictationSignal *signal = DictationSignal(button.window, NO);
    CFTimeInterval now = CACurrentMediaTime();
    if (signal.recording || (now < signal.pendingUntil &&
        (!signal.button || signal.button == button || !Visible(signal.button)))) return YES;
    if (ContrastBackdrop(button.backgroundColor, palette)) return YES;
    for (UIView *child in button.subviews) {
        if (child.tag == ArtTag || child.hidden || child.alpha < 0.55) continue;
        if ((child.layer.cornerRadius > 6 || Matches(Name(child), @"Background")) &&
            ContrastBackdrop(child.backgroundColor, palette)) return YES;
    }
    KSKDockArtwork *art = objc_getAssociatedObject(button, &dockAssociation);
    return (art.micSurface || (signal.lastTap > 0 && now - signal.lastTap < 1.2)) &&
        NativeMicHasDisc(button, palette);
}

static BOOL HasLiveDictationArtwork(UIView *button, UIView *dock, id item, UIImageView *original) {
    id controller = Object(dock, @selector(delegate)) ?: ObjectField(dock, "_delegate");
    id running = ObjectField(controller, "_dictationRunningDockItem") ?:
        ObjectField(dock, "_dictationRunningDockItem");
    if (running && (item == running ||
        (Object(running, @selector(button)) ?: Object(running, @selector(view))) == button)) return YES;
    if (original.isAnimating || original.image.images.count > 1) return YES;
    KSKDictationSignal *signal = DictationSignal(button.window, NO);
    if (signal.recording && original.layer.animationKeys.count) return YES;
    for (UIView *view in Subviews(button, 35)) {
        if (view != button && Visible(view) && IsDictationWaveform(view)) return YES;
    }
    return NO;
}

static CGRect MicCircle(CGPoint center, CGRect safe) {
    CGFloat diameter = MIN(48, MIN(CGRectGetWidth(safe), CGRectGetHeight(safe)) - 4);
    if (diameter <= 0) return CGRectNull;
    CGFloat radius = diameter / 2;
    CGFloat x = MIN(MAX(center.x, CGRectGetMinX(safe) + radius + 2), CGRectGetMaxX(safe) - radius - 2);
    CGFloat y = MIN(MAX(center.y, CGRectGetMinY(safe) + radius + 2), CGRectGetMaxY(safe) - radius - 2);
    return CGRectMake(x - radius, y - radius, diameter, diameter);
}

static BOOL MountMicRing(UIView *button, KSKDockArtwork *art, CGRect glyph, KSKPalette palette) {
    UIWindow *origin = ArtworkWindow(button);
    if (!origin) return NO;
    UIWindow *window = origin;
    if (CGRectGetHeight(origin.bounds) < 58) {
        for (UIWindow *candidate in states.keyEnumerator) {
            KSKThemeState *state = [states objectForKey:candidate];
            if (!Current(state) || !SharesKeyboardScene(origin, candidate) ||
                CGRectGetHeight(candidate.bounds) < 58 || candidate.windowLevel < origin.windowLevel) continue;
            CGRect relative = RectInView(button, glyph, candidate);
            CGRect footer = CGRectInset(state.lastArtworkFrame, -22, 0);
            CGFloat bottom = CGRectGetMaxY(state.lastArtworkFrame);
            footer.origin.y = bottom - 14;
            footer.size.height = 125;
            if (!CGRectIsEmpty(relative) && CGRectContainsPoint(footer,
                CGPointMake(CGRectGetMidX(relative), CGRectGetMidY(relative)))) {
                window = candidate;
                break;
            }
        }
    }
    CGRect nativeGlyph = RectInView(button, glyph, window);
    if (CGRectIsEmpty(nativeGlyph)) return NO;
    CGRect circle = MicCircle(CGPointMake(CGRectGetMidX(nativeGlyph), CGRectGetMidY(nativeGlyph)), window.bounds);
    if (CGRectIsEmpty(circle)) return NO;
    CGRect cover = CGRectInset(circle, -2, -2);
    UIView *host = CanvasForWindow(window);
    if (!host) return NO;
    if (!art.micSurface) {
        art.micSurface = Artwork(CGRectZero);
        art.micSurface.layer.zPosition = 12;
        art.micDisc = Artwork(CGRectZero);
        [art.micSurface addSubview:art.micDisc];
    }
    art.micSurface.frame = RectInView(window, cover, host);
    art.micSurface.backgroundColor = Color(palette.base, 1);
    art.micDisc.frame = CGRectInset(art.micSurface.bounds, 2, 2);
    art.micDisc.backgroundColor = Color(palette.base == Dark.base ? 0x5B6171 : 0x505861, 1);
    art.micDisc.layer.cornerRadius = CGRectGetWidth(art.micDisc.bounds) / 2;
    if (art.glyph.superview != art.micSurface) [art.micSurface addSubview:art.glyph];
    CGFloat size = MIN(31, CGRectGetWidth(art.micDisc.bounds) - 4);
    art.glyph.frame = CGRectMake((CGRectGetWidth(art.micSurface.bounds) - size) / 2,
        (CGRectGetHeight(art.micSurface.bounds) - size) / 2, size, size);
    art.glyph.alpha = 1;
    art.glyph.tintColor = Color(0xF5F8FC, 1);
    if (art.micSurface.superview != host) {
        [host addSubview:art.micSurface];
        NSLog(@"[KeyboardShell17] 0.9.8 canvas mic %.0fpt", CGRectGetWidth(circle));
    }
    [floatingMicButtons addObject:button];
    return YES;
}

static void ClearDockButton(UIView *button) {
    KSKDockArtwork *old = objc_getAssociatedObject(button, &dockAssociation);
    if (!old) return;
    ClearMicRing(button, old);
    if (old.micObserver && [button isKindOfClass:UIControl.class])
        [(UIControl *)button removeTarget:old.micObserver action:@selector(micTapped:)
                          forControlEvents:UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered];
    if (old.original.alpha == 0) old.original.alpha = old.originalAlpha;
    [old.glyph removeFromSuperview];
    objc_setAssociatedObject(button, &dockAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void DockFeedback(UIView *button) {
    KSKDockArtwork *art = objc_getAssociatedObject(button, &dockAssociation);
    if (!art || art.micSurface) return;
    BOOL disabled = [button respondsToSelector:@selector(isEnabled)] && !Flag(button, @selector(isEnabled));
    art.glyph.alpha = disabled ? 0.35 : Flag(button, @selector(isHighlighted)) ? 0.57 : 1;
}

void DockHighlight(UIView *button) {
    DockFeedback(button);
    KSKDockArtwork *art = objc_getAssociatedObject(button, &dockAssociation);
    if (art.role == KSKMic || DockRole(button, nil) == KSKMic) {
        BOOL highlighted = Flag(button, @selector(isHighlighted));
        NSNumber *prior = objc_getAssociatedObject(button, &micHighlightAssociation);
        if (highlighted != prior.boolValue) {
            objc_setAssociatedObject(button, &micHighlightAssociation, @(highlighted), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (highlighted) NoteMicTap(button);
        }
        QueueRefresh();
        return;
    }
    if (art.role != KSKGlobe && DockRole(button, nil) != KSKGlobe) return;
    BOOL highlighted = Flag(button, @selector(isHighlighted));
    NSNumber *previous = objc_getAssociatedObject(button, &dockHighlightAssociation);
    if ([previous boolValue] == highlighted) return;
    objc_setAssociatedObject(button, &dockHighlightAssociation, @(highlighted), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    KSKThemeState *state = button.window ? [states objectForKey:button.window] : nil;
    if (!state && docks.count == 1 && states.count == 1) state = states.objectEnumerator.nextObject;
    BeginSwitch(state);
}

NSUInteger StyleDock(UIView *dock, KSKPalette palette, BOOL active) {
    if (!dock) return 0;
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    id leftItem = Object(dock, @selector(leftDockItem)), rightItem = Object(dock, @selector(rightDockItem));
    UIView *leftButton = Object(leftItem, @selector(button)) ?: Object(leftItem, @selector(view));
    UIView *rightButton = Object(rightItem, @selector(button)) ?: Object(rightItem, @selector(view));
    for (UIView *button in @[leftButton ?: dock, rightButton ?: dock]) {
        if (button != dock && [button isKindOfClass:UIView.class] && [button isDescendantOfView:dock] &&
            ![buttons containsObject:button]) [buttons addObject:button];
    }
    for (UIView *view in Subviews(dock, 72)) {
        if ((Instance(view, @"UIKeyboardDockItemButton") || [Name(view) hasPrefix:@"UIKeyboardDockItemButton"]) &&
            ![buttons containsObject:view]) [buttons addObject:view];
    }
    CGFloat width = CGRectGetWidth(dock.bounds);
    NSUInteger result = 0;
    BOOL left = NO, right = NO;
    for (UIView *button in buttons) {
        CGRect frame = [button convertRect:button.bounds toView:dock];
        CGFloat fraction = (CGRectGetMidX(frame) - CGRectGetMinX(dock.bounds)) / MAX(width, 1);
        if (Visible(button) && fraction < 0.26) left = YES;
        if (Visible(button) && fraction > 0.74) right = YES;
    }
    for (UIView *button in buttons) {
        CGRect frame = [button convertRect:button.bounds toView:dock];
        id item = button == leftButton ? leftItem : button == rightButton ? rightItem : nil;
        KSKRole role = DockRole(button, item);
        if (role == KSKControl && buttons.count == 2 && left && right) {
            role = CGRectGetMidX(frame) < CGRectGetMidX(dock.bounds) ? KSKGlobe : KSKMic;
        }
        UIImageView *original = Object(button, @selector(imageView));
        if (![original isKindOfClass:UIImageView.class]) original = nil;
        if (!original) {
            for (UIView *child in Subviews(button, 20)) {
                if ([child isKindOfClass:UIImageView.class] && ((UIImageView *)child).image) {
                    original = (UIImageView *)child;
                    break;
                }
            }
        }
        CGRect imageFrame = original ? [original convertRect:original.bounds toView:button] : CGRectNull;
        if (CGRectIsEmpty(imageFrame) && [button isKindOfClass:UIButton.class]) {
            UIButton *control = (UIButton *)button;
            imageFrame = [control imageRectForContentRect:[control contentRectForBounds:control.bounds]];
        }
        if (role == KSKMic && CGRectIsEmpty(imageFrame) && !CGRectIsEmpty(button.bounds)) {
            imageFrame = CGRectMake(CGRectGetMidX(button.bounds) - 12, CGRectGetMidY(button.bounds) - 12, 24, 24);
        }
        BOOL allowed = role == KSKGlobe || role == KSKMic || role == KSKEmoji;
        if (!active || width < 120 || !Visible(button) || !allowed || (!original && role != KSKMic) ||
            CGRectIsEmpty(imageFrame) ||
            CGRectGetWidth(frame) < 20 || CGRectGetHeight(frame) < 18 || (result & (1u << role))) {
            ClearDockButton(button);
            continue;
        }
        if (role == KSKMic && HasLiveDictationArtwork(button, dock, item, original)) {
            ClearDockButton(button);
            result |= 1u << role;
            continue;
        }
        CGFloat size = role == KSKGlobe ? 29 : role == KSKMic ? 28 : 24;
        NSString *name = role == KSKGlobe ? @"globe" : role == KSKMic ? @"mic" : @"face.smiling";
        KSKDockArtwork *art = objc_getAssociatedObject(button, &dockAssociation);
        if (art.original != original || art.role != role) {
            ClearDockButton(button);
            UIImage *symbol = Symbol(name, size);
            if (!symbol) continue;
            art = [KSKDockArtwork new];
            art.original = original;
            art.originalAlpha = original.alpha;
            art.role = role;
            art.glyph = [[UIImageView alloc] initWithImage:symbol];
            art.glyph.tag = ArtTag;
            art.glyph.userInteractionEnabled = NO;
            art.glyph.isAccessibilityElement = NO;
            art.glyph.contentMode = UIViewContentModeScaleAspectFit;
            art.glyph.layer.zPosition = 2;
            if (role == KSKMic && [button isKindOfClass:UIControl.class]) {
                art.micObserver = [KSKMicActionObserver new];
                [(UIControl *)button addTarget:art.micObserver action:@selector(micTapped:)
                              forControlEvents:UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered];
            }
            objc_setAssociatedObject(button, &dockAssociation, art, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CGFloat d = MIN(size + 3, MIN(CGRectGetHeight(frame), CGRectGetWidth(frame)));
        CGRect target = CGRectMake(CGRectGetMidX(imageFrame) - d / 2, CGRectGetMidY(imageFrame) - d / 2, d, d);
        BOOL visibleRing = role == KSKMic && DictationEngaged(button, dock, item, palette) &&
            MountMicRing(button, art, target, palette);
        if (!visibleRing) {
            ClearMicRing(button, art);
            UIView *host = ArtworkContentView(button);
            CGRect glyphFrame = RectInView(button, target, host);
            if (CGRectIsEmpty(glyphFrame)) {
                ClearDockButton(button);
                continue;
            }
            if (!CGRectEqualToRect(art.glyph.frame, glyphFrame)) art.glyph.frame = glyphFrame;
            art.glyph.tintColor = Color(palette.ink, 1);
            DockFeedback(button);
            if (host && art.glyph.superview != host) [host addSubview:art.glyph];
        }
        if (original.alpha != 0) {
            art.originalAlpha = original.alpha;
            original.alpha = 0;
        }
        result |= 1u << role;
    }
    return result;
}

void InitializeDock(void) {
    renderingNativeArt = [NSHashTable weakObjectsHashTable];
    dictationIndicators = [NSHashTable weakObjectsHashTable];
    dictationSignals = [NSMapTable weakToStrongObjectsMapTable];
    floatingMicButtons = [NSHashTable weakObjectsHashTable];
}

BOOL RegisterDictationIndicator(UIView *view) {
    if (!IsDictationIndicator(view)) return NO;
    [dictationIndicators addObject:view];
    return YES;
}

BOOL RenderingDockArtwork(UIView *view) {
    return [renderingNativeArt containsObject:view];
}

UIImageView *VisibleDockGlyph(UIView *button) {
    KSKDockArtwork *art = objc_getAssociatedObject(button, &dockAssociation);
    return art.glyph.image && Visible(art.glyph) ? art.glyph : nil;
}

void PruneDockArtwork(void) {
    for (UIView *button in floatingMicButtons.allObjects) {
        if (PreparingSnapshot(button.window)) continue;
        if (!Visible(button) || !Ancestor(button, @"UIKeyboardDockView")) ClearDockButton(button);
    }
}

void NoteDockTap(UIView *dock, UIView *button) {
    KSKDockArtwork *art = objc_getAssociatedObject(button, &dockAssociation);
    if (art.role == KSKGlobe || DockRole(button, nil) == KSKGlobe) {
        KSKThemeState *state = dock.window ? [states objectForKey:dock.window] : nil;
        if (!state && states.count == 1) state = states.objectEnumerator.nextObject;
        BeginSwitch(state);
    } else {
        id right = Object(dock, @selector(rightDockItem));
        id item = (Object(right, @selector(button)) ?: Object(right, @selector(view))) == button ? right : nil;
        if (art.role == KSKMic || DockRole(button, item) == KSKMic) NoteMicTap(button);
    }
}
