#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

NSHashTable<UIView *> *docks;
NSHashTable<UIView *> *backdrops;
NSHashTable<UIView *> *layouts;
BOOL refreshing;
static BOOL refreshQueued, observingKeyboardTouch;
static NSUInteger nativeKeyplaneDrawDepth;
static char chromeScanAssociation, dockStyleAssociation;

static NSHashTable<UIView *> *variantMenus;

NSMapTable<UIWindow *, KSKThemeState *> *states;

void RegisterLayout(UIView *layout) {
    [layouts addObject:layout];
}

static void DiscoverChrome(UIView *layout) {
    UIView *root = Ancestor(layout, @"UIInputSetContainerView") ?: Ancestor(layout, @"UIInputSetHostView");
    if (!root || objc_getAssociatedObject(root, &chromeScanAssociation)) return;
    objc_setAssociatedObject(root, &chromeScanAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (UIView *view in Subviews(root, 260)) {
        if (IsBackdrop(view)) [backdrops addObject:view];
        else if (RegisterCandidateView(view) || RegisterDictationIndicator(view)) continue;
        else if (Instance(view, @"UIKeyboardDockView")) [docks addObject:view];
    }
}

void KSGInitializeContours(void);
void KSGRefreshContours(NSMapTable<UIWindow *, UIView *> *frontLayouts,
                        NSMapTable<UIWindow *, UIView *> *frontPlanes);

static void Refresh(void) {
    if (applicationSnapshotPending && !captureWindow) return;
    NSMapTable<UIWindow *, UIView *> *frontLayouts = [NSMapTable strongToStrongObjectsMapTable];
    NSMapTable<UIWindow *, UIView *> *frontPlanes = [NSMapTable strongToStrongObjectsMapTable];
    for (UIView *layout in layouts.allObjects) {
        if (!Visible(layout) || PreparingSnapshot(layout.window)) continue;
        UIView *front = [frontLayouts objectForKey:layout.window];
        if (IsInFront(layout, front)) [frontLayouts setObject:layout forKey:layout.window];
    }
    for (UIWindow *window in frontLayouts.keyEnumerator) {
        UIView *layout = [frontLayouts objectForKey:window];
        DiscoverChrome(layout);
        NSArray<UIView *> *nodes = Subviews(layout, 320);
        UIView *plane = ActivePlane(layout, nodes);
        if (plane) [frontPlanes setObject:plane forKey:window];
    }

    NSMapTable<UIView *, NSNumber *> *dockStyles = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableSet<UIView *> *seenBackings = [NSMutableSet set];
    NSMutableSet<UIView *> *styledDocks = [NSMutableSet set];
    NSMapTable<UIView *, NSNumber *> *dockColors = [NSMapTable strongToStrongObjectsMapTable];
    UIView *active = Object(NSClassFromString(@"UIKeyboardImpl"), @selector(activeInstance));
    if (![active isKindOfClass:UIView.class]) active = nil;
    UIWindow *onlyWindow = frontLayouts.count == 1 ? frontLayouts.keyEnumerator.nextObject : nil;
    for (UIView *dock in docks.allObjects) {
        if (PreparingSnapshot(dock.window)) continue;
        UIWindow *window = [frontLayouts objectForKey:dock.window] ? dock.window : onlyWindow;
        UIView *layout = window ? [frontLayouts objectForKey:window] : nil;
        UIView *impl = layout ? KeyboardImpl(layout) : Ancestor(dock, @"UIKeyboardImpl") ?: active;
        UIView *plane = window ? [frontPlanes objectForKey:window] : nil;
        KSKThemeState *state = window ? [states objectForKey:window] : nil;
        KSKPalette palette = plane ? Palette(plane) : state.atlas ? state.palette : Palette(dock);
        BOOL style = Visible(dock) && !IsSecure(layout, impl);
        NSUInteger last = [objc_getAssociatedObject(dock, &dockStyleAssociation) unsignedIntegerValue];
        NSUInteger roles = StyleDock(dock, palette, style);
        NSNumber *roleNumber = @(roles);
        [dockStyles setObject:roleNumber forKey:dock];
        if (style && CGRectGetWidth(dock.bounds) >= 210) {
            [styledDocks addObject:dock];
            [dockColors setObject:@(palette.base) forKey:dock];
        }
        if (last != roles) {
            objc_setAssociatedObject(dock, &dockStyleAssociation, roleNumber, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSLog(@"[KeyboardShell17] 0.9.8 dock globe=%d dictation=%d",
                  (roles & (1u << KSKGlobe)) != 0, (roles & (1u << KSKMic)) != 0);
        }
    }

    KSGRefreshGaussian(frontLayouts, frontPlanes);

    for (UIWindow *window in states.keyEnumerator.allObjects) {
        if ([frontLayouts objectForKey:window] || PreparingSnapshot(window) ||
            CACurrentMediaTime() < foregroundRebuildUntil) continue;
        Reset([states objectForKey:window]);
        [states removeObjectForKey:window];
    }
    for (UIWindow *window in frontLayouts.keyEnumerator) {
        UIView *layout = [frontLayouts objectForKey:window];
        RefreshLayout(layout, [frontPlanes objectForKey:window], dockStyles);
        DiscoverLiveCandidates([states objectForKey:window]);
    }
    KSKThemeState *onlyState = onlyWindow ? [states objectForKey:onlyWindow] : nil;
    for (UIView *dock in styledDocks) {
        KSKThemeState *state = dock.window ? [states objectForKey:dock.window] : nil;
        if (!state) state = onlyState;
        NSUInteger previousColor = [[dockColors objectForKey:dock] unsignedIntegerValue];
        KSKPalette palette = state.atlas ? state.palette : previousColor == Dark.base ? Dark : Light;
        if (palette.base != previousColor) StyleDock(dock, palette, YES);
        PaintBacking(dock, palette, seenBackings);
    }
    for (UIView *backing in backdrops.allObjects) {
        if (PreparingSnapshot(backing.window)) continue;
        KSKThemeState *state = backing.window ? [states objectForKey:backing.window] : nil;
        if (!state) state = onlyState;
        PaintKeyboardBackdrop(backing, state, seenBackings);
    }
    RefreshCandidateBars(onlyState);
    for (UIView *menu in variantMenus.allObjects) {
        if (PreparingSnapshot(menu.window)) continue;
        KSKThemeState *state = menu.window ? [states objectForKey:menu.window] : nil;
        if (!state && states.count == 1) {
            KSKThemeState *candidate = states.objectEnumerator.nextObject;
            if (RelatedKeyboardWindows(candidate.plane.window, menu.window)) state = candidate;
        }
        if (Current(state) && ActiveMenu(menu)) {
            PaintBacking(menu, state.palette, seenBackings);
            TintNativeBackground(menu, state.palette, YES);
        } else ClearNativeBackground(menu);
    }
    PruneDockArtwork();
    RefreshKeyboardOutlines();
    PruneKeyboardViews(seenBackings);
    KSGRefreshGaussian(frontLayouts, frontPlanes);
    KSGRefreshContours(frontLayouts, frontPlanes);
}

void RefreshImmediately(void) {
    if (!NSThread.isMainThread || refreshing || (applicationSnapshotPending && !captureWindow)) return;
    refreshing = YES;
    @try {
        [UIView performWithoutAnimation:^{ Refresh(); }];
    } @finally {
        refreshing = NO;
    }
}

void QueueRefresh(void) {
    if (refreshQueued || applicationSnapshotPending || refreshing) return;
    refreshQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        refreshQueued = NO;
        RefreshImmediately();
    });
}

static void Observe(UIView *view) {
    if (!NSThread.isMainThread || PreparingSnapshot(view.window) || RenderingDockArtwork(view)) return;
    if (Instance(view, @"UIKeyboardLayoutStar")) {
        [layouts addObject:view];
        QueueRefresh();
    } else if (IsPlane(view)) {
        if (nativeKeyplaneDrawDepth) return;
        UIView *layout = Ancestor(view, @"UIKeyboardLayoutStar");
        if (!layout) { QueueRefresh(); return; }
        [layouts addObject:layout];
        KSKThemeState *state = StateForLayout(layout);
        CGRect frame = RectInView(view, view.bounds, view.window);
        if (!Current(state) || state.plane != view || !CGRectEqualToRect(frame, state.lastArtworkFrame)) {
            if (Visible(view)) RefreshImmediately();
            QueueRefresh();
        } else {
            RefreshNativeKeyplaneImages(view);
        }
    } else if (Instance(view, @"UIKeyboardDockView") || Instance(view, @"UIKeyboardDockItemButton")) {
        UIView *dock = Ancestor(view, @"UIKeyboardDockView");
        if (dock) [docks addObject:dock];
        QueueRefresh();
    } else if (IsBackdrop(view)) {
        [backdrops addObject:view];
        QueueRefresh();
    } else if (RegisterCandidateView(view) || RegisterDictationIndicator(view)) {
        if (Visible(view)) RefreshImmediately();
        QueueRefresh();
    } else if (IsPreviewView(view) || Instance(view, @"UIKBKeyView") || Instance(view, @"UIKBContainerKeyView")) {
        [UIView performWithoutAnimation:^{ UpdateKeyArtwork(view); }];
    } else if (Instance(view, @"UIKeyboardImpl") || Instance(view, @"UIInputSetHostView") ||
               Instance(view, @"UIInputSetContainerView")) {
        QueueRefresh();
    }
}

static BOOL VoidMethod(Method method, unsigned int arguments) {
    if (!method || method_getNumberOfArguments(method) != arguments + 2) return NO;
    char type[16];
    method_getReturnType(method, type, sizeof(type));
    return strcmp(type, @encode(void)) == 0;
}

void Install(Class cls, SEL selector, Method method, IMP replacement) {
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method)))
        class_replaceMethod(cls, selector, replacement, method_getTypeEncoding(method));
}

static void HookVoid(NSString *name, SEL selector) {
    Class cls = NSClassFromString(name);
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 0)) return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *view) {
        ((void (*)(id, SEL))original)(view, selector);
        Observe(view);
    }));
}

static void HookFlag(NSString *name, SEL selector, void (*after)(UIView *)) {
    Class cls = NSClassFromString(name);
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 1)) return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *view, BOOL value) {
        ((void (*)(id, SEL, BOOL))original)(view, selector, value);
        if (NSThread.isMainThread) after(view);
    }));
}

static void HookObject(NSString *name, SEL selector, void (^after)(UIView *, id)) {
    Class cls = NSClassFromString(name);
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 1)) return;
    char type[64];
    method_getArgumentType(method, 2, type, sizeof(type));
    if (*type != '@') return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *view, id object) {
        ((void (*)(id, SEL, id))original)(view, selector, object);
        if (NSThread.isMainThread) after(view, object);
    }));
}

static void HookKeyboardTouches(NSString *name, SEL selector, BOOL begin) {
    Class cls = NSClassFromString(name);
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 2)) return;
    char touchesType[16], eventType[16];
    method_getArgumentType(method, 2, touchesType, sizeof(touchesType));
    method_getArgumentType(method, 3, eventType, sizeof(eventType));
    if (*touchesType != '@' || *eventType != '@') return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *layout, NSSet<UITouch *> *touches, UIEvent *event) {
        if (!NSThread.isMainThread || observingKeyboardTouch) {
            ((void (*)(id, SEL, id, id))original)(layout, selector, touches, event);
            return;
        }
        observingKeyboardTouch = YES;
        if (begin) AnchorPreviewTouch(layout, touches);
        ((void (*)(id, SEL, id, id))original)(layout, selector, touches, event);
        observingKeyboardTouch = NO;
        if (begin) ProbeKeyPreview(layout);
        else {
            KSKThemeState *state = StateForLayout(layout);
            if (state.previewSource && !Visible(state.previewSource)) ClearPreview(state);
        }
    }));
}

static void NativeKeyplaneImageChanged(UIView *imageView) {
    if (!NSThread.isMainThread) return;
    UIView *plane = Ancestor(imageView, @"UIKBKeyplaneView");
    if (!Visible(plane) || PreparingSnapshot(plane.window)) return;
    if (!nativeKeyplaneDrawDepth) QueueRefresh();
}

static void HookNativeKeyplaneRender(SEL selector) {
    Class cls = NSClassFromString(@"UIKBKeyplaneView");
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 1)) return;
    char type[16];
    method_getArgumentType(method, 2, type, sizeof(type));
    if (*type != '@') return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *plane, id value) {
        if (!NSThread.isMainThread) {
            ((void (*)(id, SEL, id))original)(plane, selector, value);
            return;
        }
        nativeKeyplaneDrawDepth++;
        @try {
            ((void (*)(id, SEL, id))original)(plane, selector, value);
        } @finally {
            nativeKeyplaneDrawDepth--;
        }
        if (!nativeKeyplaneDrawDepth) Observe(plane);
    }));
}

static void HookKeyplaneImageCommits(void) {
    Class cls = NSClassFromString(@"UIKBSplitImageView");
    SEL selector = @selector(setImage:cachedWidth:keyplane:);
    Method method = class_getInstanceMethod(cls, selector);
    if (VoidMethod(method, 3)) {
        char image[16], width[16], tree[16];
        method_getArgumentType(method, 2, image, sizeof(image));
        method_getArgumentType(method, 3, width, sizeof(width));
        method_getArgumentType(method, 4, tree, sizeof(tree));
        if (*image == '@' && !strcmp(width, @encode(CGFloat)) && *tree == '@') {
            IMP original = method_getImplementation(method);
            Install(cls, selector, method, imp_implementationWithBlock(^(UIView *view, id bitmap, CGFloat size, id keyplane) {
                ((void (*)(id, SEL, id, CGFloat, id))original)(view, selector, bitmap, size, keyplane);
                NativeKeyplaneImageChanged(view);
            }));
        }
    }
    SEL splitSelector = @selector(setImage:splitLeft:splitRight:keyplane:);
    method = class_getInstanceMethod(cls, splitSelector);
    if (!VoidMethod(method, 4)) return;
    for (unsigned int index = 2; index < 6; index++) {
        char type[16];
        method_getArgumentType(method, index, type, sizeof(type));
        if (*type != '@') return;
    }
    IMP original = method_getImplementation(method);
    Install(cls, splitSelector, method, imp_implementationWithBlock(^(UIView *view, id image, id left, id right, id keyplane) {
        ((void (*)(id, SEL, id, id, id, id))original)(view, splitSelector, image, left, right, keyplane);
        NativeKeyplaneImageChanged(view);
    }));
}

static void HookPress(void) {
    Class cls = NSClassFromString(@"UIKBKeyplaneView");
    SEL selector = @selector(setState:forKey:);
    Method method = class_getInstanceMethod(cls, selector);
    if (VoidMethod(method, 2)) {
        char state[64], key[64];
        method_getArgumentType(method, 2, state, sizeof(state));
        method_getArgumentType(method, 3, key, sizeof(key));
        if (*state && strchr("cCsSiIlLqQB", *state) && *key == '@') {
            IMP original = method_getImplementation(method);
            // UIKit's arm64 variants pass the integer state and key in general-purpose registers.
            Install(cls, selector, method, imp_implementationWithBlock(^(UIView *view, uintptr_t value, id object) {
                ((void (*)(id, SEL, uintptr_t, id))original)(view, selector, value, object);
                if (!NSThread.isMainThread) return;
                if ((int32_t)value <= 0) Press(view, object, NO);
            }));
        }
    }

    cls = NSClassFromString(@"UIKeyboardLayoutStar");
    selector = @selector(touchDownWithKey:atPoint:executionContext:);
    method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 3)) return;
    char key[64], point[64], context[64];
    method_getArgumentType(method, 2, key, sizeof(key));
    method_getArgumentType(method, 3, point, sizeof(point));
    method_getArgumentType(method, 4, context, sizeof(context));
    if (*key != '@' || strcmp(point, @encode(CGPoint)) ||
        !*context || !strchr("@^cCsSiIlLqQB", *context)) return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *view, id object, CGPoint at, uintptr_t execution) {
        if (NSThread.isMainThread) Press(view, object, YES);
        ((void (*)(id, SEL, id, CGPoint, uintptr_t))original)(view, selector, object, at, execution);
        if (NSThread.isMainThread && !observingKeyboardTouch) ProbeKeyPreview(view);
    }));
}

static void HookReturnPresentation(NSString *name, SEL selector) {
    Class cls = NSClassFromString(name);
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 3)) return;
    char flag[16], title[16], type[16];
    method_getArgumentType(method, 2, flag, sizeof(flag));
    method_getArgumentType(method, 3, title, sizeof(title));
    method_getArgumentType(method, 4, type, sizeof(type));
    if (strcmp(flag, @encode(BOOL)) || *title != '@' || !*type || !strchr("iIqQ", *type)) return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *view, BOOL enabled, id label, uintptr_t value) {
        ((void (*)(id, SEL, BOOL, id, uintptr_t))original)(view, selector, enabled, label, value);
        if (!NSThread.isMainThread) return;
        UIView *layout = Ancestor(view, @"UIKeyboardLayoutStar");
        if (!layout) return;
        RecordReturnPresentation(layout, enabled, label, value);
        [layouts addObject:layout];
        QueueRefresh();
    }));
}

static void RefreshAfterFlag(UIView *view) {
    Observe(view);
    QueueRefresh();
}

static void HookDockTap(void) {
    Class cls = NSClassFromString(@"UIKeyboardDockView");
    SEL selector = @selector(_dockItemButtonWasTapped:withEvent:);
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 2)) return;
    char buttonType[16], eventType[16];
    method_getArgumentType(method, 2, buttonType, sizeof(buttonType));
    method_getArgumentType(method, 3, eventType, sizeof(eventType));
    if (*buttonType != '@' || *eventType != '@') return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(UIView *dock, id button, id event) {
        if (NSThread.isMainThread && [button isKindOfClass:UIView.class]) NoteDockTap(dock, button);
        ((void (*)(id, SEL, id, id))original)(dock, selector, button, event);
        if (NSThread.isMainThread) QueueRefresh();
    }));
}

static void HookDictationStatus(NSString *name, SEL selector, BOOL started) {
    Class cls = NSClassFromString(name);
    Method method = class_getInstanceMethod(cls, selector);
    if (!VoidMethod(method, 0)) return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^(id owner) {
        ((void (*)(id, SEL))original)(owner, selector);
        if (NSThread.isMainThread) NoteDictationStatus(owner, started);
        else dispatch_async(dispatch_get_main_queue(), ^{ NoteDictationStatus(owner, started); });
    }));
}

__attribute__((constructor)) static void Start(void) {
    @autoreleasepool {
        states = [NSMapTable weakToStrongObjectsMapTable];
        docks = [NSHashTable weakObjectsHashTable];
        backdrops = [NSHashTable weakObjectsHashTable];
        variantMenus = [NSHashTable weakObjectsHashTable];
        InitializeKeyboardViews();
        InitializeCandidates();
        InitializeDock();
        InitializeSnapshots();
        KSGInitializeContours();
        layouts = [NSHashTable weakObjectsHashTable];
        NSArray<NSString *> *types = @[@"UIKeyboardImpl", @"UIKeyboardLayoutStar", @"UIKBKeyplaneView",
            @"TUIKeyplaneView", @"UIKeyboardDockView", @"UIKeyboardDockItemButton", @"UIKeyboardMenuView",
            @"UIInputSetHostView", @"UIInputSetContainerView",
            @"UIKeyboardInputModeMenuView", @"UIKeyboardInputModeListView", @"UIKBInputBackdropView", @"_UIKBInputBackdropView",
            @"TUICandidateView", @"TUICandidateBar", @"UIKeyboardCandidateView", @"UIKeyboardCandidateBar",
            @"TUICandidateGrid", @"TUICandidateCollectionView", @"UIKBCandidateCollectionView", @"TUICandidateBackdropView",
            @"UIKeyboardCandidateGrid", @"UIKeyboardCandidateGridCollectionView", @"UIKeyboardCandidateGridOverlayBackgroundView",
            @"TUICandidateArrowButton", @"UIKeyboardCandidateToggleButton", @"UIKeyboardCandidateInlineFloatingToggleButton",
            @"TUIDictationAccessory", @"TUIDictationAccessoryView", @"TUIDictationIndicatorView",
            @"UIKeyboardDictationStarkDoneButton", @"UIKBKeyView", @"UIKBContainerKeyView", @"UIKBBlurredKeyView", @"UIKBFloatingKeyView", @"_UIKBBlurredKeyView", @"_UIKBFloatingKeyView",
            @"UIKBKeyPreviewView"];
        for (NSString *name in types) {
            HookVoid(name, @selector(layoutSubviews));
            HookVoid(name, @selector(didMoveToWindow));
        }
        NSArray<NSString *> *keyArtTypes = @[@"UIKBKeyView", @"UIKBContainerKeyView",
                                               @"UIKBBlurredKeyView", @"UIKBFloatingKeyView", @"_UIKBBlurredKeyView", @"_UIKBFloatingKeyView",
                                               @"UIKBKeyPreviewView"];
        for (NSString *name in keyArtTypes) {
            HookVoid(name, @selector(didMoveToSuperview));
            HookVoid(name, @selector(prepareForDisplay));
            HookFlag(name, @selector(setHighlighted:), Observe);
            HookObject(name, @selector(displayLayer:), ^(UIView *view, id layer) {
                (void)layer;
                Observe(view);
            });
        }
        for (NSString *name in @[@"UIKBKeyplaneView", @"TUIKeyplaneView", @"UIKeyboardMenuView",
                                  @"UIKeyboardInputModeMenuView", @"UIKeyboardInputModeListView",
                                  @"UIKBInputBackdropView", @"UIKBKeyView", @"UIKBBlurredKeyView", @"UIKBFloatingKeyView"])
            HookFlag(name, @selector(setHidden:), Observe);
        for (NSString *name in @[@"TUICandidateArrowButton", @"UIKeyboardCandidateToggleButton",
                                  @"UIKeyboardCandidateInlineFloatingToggleButton"]) {
            HookFlag(name, @selector(setHighlighted:), Observe);
            HookFlag(name, @selector(setSelected:), Observe);
            HookFlag(name, @selector(setHidden:), Observe);
        }
        HookFlag(@"TUIDictationAccessory", @selector(setHidden:), Observe);
        HookFlag(@"UIKeyboardDictationStarkDoneButton", @selector(setHidden:), Observe);
        HookFlag(@"UIKeyboardDockItemButton", @selector(setHighlighted:), DockHighlight);
        HookFlag(@"UIKeyboardDockItemButton", @selector(setSelected:), DockHighlight);
        HookDockTap();
        HookFlag(@"UIKeyboardDockItemButton", @selector(setEnabled:), DockFeedback);
        HookVoid(@"UIKeyboardImpl", @selector(updateLayout));
        for (NSString *name in @[@"UIKeyboardImpl", @"UIKeyboardSceneDelegate", @"InputUISceneDelegate"]) {
            HookDictationStatus(name, @selector(streamingDictationDidBegin), YES);
            HookDictationStatus(name, @selector(streamingDictationDidEnd), NO);
            HookDictationStatus(name, @selector(dictationRecordingDidEnd), NO);
        }
        HookVoid(@"UIKeyboardDockView", @selector(updateDictationButton));
        HookVoid(@"UIKeyboardLayoutStar", @selector(updateReturnKey));
        HookVoid(@"UIKeyboardImpl", @selector(updateReturnKey));
        HookFlag(@"UIKeyboardLayoutStar", @selector(updateReturnKey:), RefreshAfterFlag);
        HookFlag(@"UIKeyboardImpl", @selector(updateReturnKey:), RefreshAfterFlag);
        HookFlag(@"UIKeyboardImpl", @selector(setReturnKeyEnabled:), RefreshAfterFlag);
        HookReturnPresentation(@"UIKeyboardLayoutStar", @selector(setReturnKeyEnabled:withDisplayName:withType:));
        HookReturnPresentation(@"UIKeyboardLayoutStar", @selector(_setReturnKeyEnabled:withDisplayName:withType:));
        HookReturnPresentation(@"UIKBKeyplaneView", @selector(setReturnKeyEnabled:withDisplayName:withType:));
        HookVoid(@"UIKBKeyplaneView", @selector(prepareForDisplay));
        HookNativeKeyplaneRender(@selector(drawContentsOfRenderers:));
        HookNativeKeyplaneRender(@selector(displayLayer:));
        HookKeyplaneImageCommits();
        for (NSString *name in @[@"UIKBKeyplaneView", @"UIKeyboardLayoutStar", @"UIKeyboardImpl",
                                  @"UIInputSetHostView", @"UIInputSetContainerView", @"UIRemoteKeyboardWindow"])
            HookKeyboardSnapshot(name);
        HookObject(@"UIKeyboardLayoutStar", @selector(setKeyplaneName:), ^(UIView *view, id value) {
            (void)value;
            KSKThemeState *state = StateForLayout(view);
            id tree = Object(view, @selector(keyplane));
            if (tree && tree != state.tree) BeginSwitch(state);
            Observe(view);
        });
        HookObject(@"UIKBKeyView", @selector(setPopupMenu:), ^(UIView *view, id menu) {
            if ([menu isKindOfClass:UIView.class]) {
                [variantMenus addObject:menu];
            }
            if (IsPreviewView(view.superview)) UpdateKeyArtwork(view.superview);
            QueueRefresh();
        });
        HookPress();
        for (NSString *name in @[@"UIKeyboardLayout", @"UIKeyboardLayoutStar"]) {
            HookKeyboardTouches(name, @selector(touchesBegan:withEvent:), YES);
            HookKeyboardTouches(name, @selector(touchesEnded:withEvent:), NO);
            HookKeyboardTouches(name, @selector(touchesCancelled:withEvent:), NO);
        }
        NSLog(@"[KeyboardShell17] 0.9.8 loaded in %@", NSProcessInfo.processInfo.processName);
    }
}
