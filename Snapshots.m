#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

@interface KSKNotesSnapshot : NSObject
@property (nonatomic, strong) UIView *surface;
@property (nonatomic) CFTimeInterval preparedAt;
@end
@implementation KSKNotesSnapshot
- (void)dealloc { [_surface removeFromSuperview]; }
@end

static NSMapTable<UIWindow *, KSKNotesSnapshot *> *notesSnapshots;

static NSHashTable<UIScene *> *snapshotScenes;
BOOL applicationSnapshotPending;

__weak UIWindow *captureWindow;
CFTimeInterval foregroundRebuildUntil;
static BOOL takingKeyboardSnapshot;

BOOL PreparingSnapshot(UIWindow *window) {
    if (window && window == captureWindow) return NO;
    return applicationSnapshotPending ||
        (window.windowScene && [snapshotScenes containsObject:window.windowScene]);
}

static BOOL PrepareKeyboardSnapshot(UIView *view) {
    if (!NSThread.isMainThread || !Visible(view)) return NO;
    UIView *layout = Ancestor(view, @"UIKeyboardLayoutStar");
    if (!layout) {
        for (UIView *child in Subviews(view, 260)) {
            if (Instance(child, @"UIKeyboardLayoutStar") && Visible(child)) { layout = child; break; }
        }
    }
    if (!layout || IsSecure(layout, KeyboardImpl(layout))) return NO;
    RegisterLayout(layout);
    UIWindow *previous = captureWindow;
    captureWindow = layout.window;
    RefreshImmediately();
    captureWindow = previous;
    KSKThemeState *state = StateForLayout(layout);
    return Current(state) && state.plane.window == layout.window &&
        (view == state.plane || [state.plane isDescendantOfView:view]);
}

void HookKeyboardSnapshot(NSString *name) {
    Class cls = NSClassFromString(name);
    SEL selector = @selector(snapshotViewAfterScreenUpdates:);
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != 3) return;
    char resultType[12], updatesType[12];
    method_getReturnType(method, resultType, sizeof(resultType));
    method_getArgumentType(method, 2, updatesType, sizeof(updatesType));
    if (*resultType != '@' || strcmp(updatesType, @encode(BOOL))) return;
    IMP original = method_getImplementation(method);
    Install(cls, selector, method, imp_implementationWithBlock(^id(UIView *view, BOOL afterUpdates) {
        if (!NSThread.isMainThread || takingKeyboardSnapshot)
            return ((id (*)(id, SEL, BOOL))original)(view, selector, afterUpdates);
        takingKeyboardSnapshot = YES;
        BOOL themed = PrepareKeyboardSnapshot(view);
        id shot = ((id (*)(id, SEL, BOOL))original)(view, selector, afterUpdates || themed);
        takingKeyboardSnapshot = NO;
        if (themed) QueueRefresh();
        return shot;
    }));
}

static void ResumeKeyboardPainting(void) {
    applicationSnapshotPending = NO;
    if (CACurrentMediaTime() >= foregroundRebuildUntil) {
        foregroundRebuildUntil = CACurrentMediaTime() + 0.40;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.40 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ QueueRefresh(); });
    }
    RefreshImmediately();
    QueueRefresh();
}

static BOOL IsNotesProcess(void) {
    return [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.mobilenotes"];
}

static UIWindow *NotesWindowInScene(UIWindowScene *scene, UIScreen *screen) {
    UIWindow *result = nil;
    for (UIWindow *window in scene.windows) {
        if (window.windowLevel != UIWindowLevelNormal || !window.rootViewController ||
            window.screen != screen || window.hidden || window.alpha <= 0.02 ||
            Matches(Name(window), @"KeyboardWindow|TextEffectsWindow|InputSet")) continue;
        if (window.isKeyWindow) return window;
        if (!result) result = window;
    }
    return result;
}

static UIWindow *NotesContentWindow(UIWindow *keyboard, UIScene *scene) {
    if ([scene isKindOfClass:UIWindowScene.class])
        return NotesWindowInScene((UIWindowScene *)scene, keyboard.screen);
    UIWindow *result = NotesWindowInScene(keyboard.windowScene, keyboard.screen);
    if (result) return result;

    for (UIScene *connected in UIApplication.sharedApplication.connectedScenes) {
        if (![connected isKindOfClass:UIWindowScene.class] ||
            (connected.activationState != UISceneActivationStateForegroundActive &&
             connected.activationState != UISceneActivationStateForegroundInactive)) continue;
        UIWindow *candidate = NotesWindowInScene((UIWindowScene *)connected, keyboard.screen);
        if (!candidate) continue;
        if (result && result != candidate) return nil;
        result = candidate;
    }
    return result;
}

static CGRect NotesKeyboardBounds(UIView *plane, UIWindow *window) {
    CGRect keys = RectInView(plane, plane.bounds, window);
    if (CGRectIsEmpty(keys) || CGRectGetWidth(keys) < 275 ||
        CGRectGetWidth(keys) < CGRectGetWidth(window.bounds) * 0.67 ||
        CGRectGetMaxY(keys) < CGRectGetMaxY(window.bounds) - 150 ||
        !CGRectContainsRect(CGRectInset(window.bounds, -2, -2), keys)) return CGRectNull;
    CGRect keyboard = KeyboardSurfaceBounds(plane, window);
    return CGRectIntersection(keyboard, window.bounds);
}

static void RememberNotesKeyboard(UIScene *scene) {
    if (!IsNotesProcess()) return;
    for (UIWindow *keyboardWindow in states.keyEnumerator) {
        KSKThemeState *state = [states objectForKey:keyboardWindow];
        UIView *plane = state.plane;
        if (!Current(state) || IsSecure(state.layout, state.keyboardImpl) || state.slots.count < 8) continue;
        if (scene && keyboardWindow.windowScene && keyboardWindow.windowScene != scene && states.count > 1) continue;
        UIWindow *content = NotesContentWindow(keyboardWindow, scene);
        if (!content) continue;
        CGRect frame = NotesKeyboardBounds(plane, content);
        if (CGRectIsEmpty(frame)) continue;
        KSKNotesSnapshot *saved = [notesSnapshots objectForKey:content];
        if (saved && CGRectEqualToRect(saved.surface.frame, frame) &&
            CACurrentMediaTime() - saved.preparedAt < 0.25) continue;

        UIView *surface = Artwork(frame);
        surface.backgroundColor = Color(state.palette.base, 1);
        RoundKeyboardSnapshot(surface, content);
        surface.layer.zPosition = 96;
        BOOL pinyin = IsPinyin(state.layout, state.keyboardImpl, KeyName(state.tree));
        // Reuse our fixed key artwork. The app's view, document, and suggestions are not captured.
        for (KSKSlot *slot in state.slots) {
            CGRect keyRect = CGRectOffset(slot.cap.frame, plane.bounds.origin.x, plane.bounds.origin.y);
            CGRect capFrame = RectInView(plane, keyRect, content);
            if (CGRectIsEmpty(capFrame) || !CGRectContainsRect(CGRectInset(frame, -1, -1), capFrame)) continue;
            UIView *cap = Artwork(CGRectOffset(capFrame, -frame.origin.x, -frame.origin.y));
            DrawCap(slot, cap, state.palette, pinyin);
            [surface addSubview:cap];
        }
        for (UIView *dock in docks.allObjects) {
            if (!Visible(dock) || !RelatedKeyboardWindows(keyboardWindow, dock.window)) continue;
            for (UIView *button in Subviews(dock, 48)) {
                UIImageView *dockGlyph = VisibleDockGlyph(button);
                if (!dockGlyph) continue;
                CGRect iconFrame = RectInView(dockGlyph, dockGlyph.bounds, content);
                if (CGRectIsEmpty(iconFrame) || !CGRectContainsRect(frame, iconFrame)) continue;
                UIImageView *glyph = [[UIImageView alloc] initWithImage:dockGlyph.image];
                glyph.frame = CGRectOffset(iconFrame, -frame.origin.x, -frame.origin.y);
                glyph.contentMode = UIViewContentModeScaleAspectFit;
                glyph.tintColor = dockGlyph.tintColor;
                [surface addSubview:glyph];
            }
        }
        KSKNotesSnapshot *snapshot = [KSKNotesSnapshot new];
        snapshot.surface = surface;
        snapshot.preparedAt = CACurrentMediaTime();
        [notesSnapshots setObject:snapshot forKey:content];
    }
}

static void InstallNotesSnapshotArtwork(UIScene *scene) {
    if (!IsNotesProcess()) return;
    for (UIWindow *window in notesSnapshots.keyEnumerator.allObjects) {
        if (scene && window.windowScene != scene) continue;
        if (window.windowScene.activationState != UISceneActivationStateBackground) continue;
        KSKNotesSnapshot *snapshot = [notesSnapshots objectForKey:window];
        if (CACurrentMediaTime() - snapshot.preparedAt > 3.0 ||
            !CGRectContainsRect(window.bounds, snapshot.surface.frame)) {
            [notesSnapshots removeObjectForKey:window];
            continue;
        }
        if (snapshot.surface.superview == window) continue;
        [UIView performWithoutAnimation:^{ [window addSubview:snapshot.surface]; }];
        NSLog(@"[KeyboardShell17] 0.9.8 Notes snapshot keyboard artwork");
    }
}

static void RemoveNotesSnapshotArtwork(UIScene *scene) {
    for (UIWindow *window in notesSnapshots.keyEnumerator.allObjects) {
        if (!scene || window.windowScene == scene) [notesSnapshots removeObjectForKey:window];
    }
}

static void ObserveSnapshotLifecycle(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSOperationQueue *main = NSOperationQueue.mainQueue;
    for (NSNotificationName name in @[UIApplicationWillResignActiveNotification,
                                     UIApplicationDidEnterBackgroundNotification]) {
        [center addObserverForName:name object:nil queue:main usingBlock:^(NSNotification *note) {
            if ([note.name isEqualToString:UIApplicationWillResignActiveNotification]) {
                RememberNotesKeyboard(nil);
                RefreshImmediately();
            } else {
                InstallNotesSnapshotArtwork(nil);
            }
            applicationSnapshotPending = YES;
        }];
    }
    for (NSNotificationName name in @[UIApplicationWillEnterForegroundNotification,
                                     UIApplicationDidBecomeActiveNotification]) {
        [center addObserverForName:name object:nil queue:main usingBlock:^(NSNotification *note) {
            (void)note;
            RemoveNotesSnapshotArtwork(nil);
            ResumeKeyboardPainting();
        }];
    }
    for (NSNotificationName name in @[UISceneWillDeactivateNotification, UISceneDidEnterBackgroundNotification]) {
        [center addObserverForName:name object:nil queue:main usingBlock:^(NSNotification *note) {
            UIScene *scene = [note.object isKindOfClass:UIScene.class] ? note.object : nil;
            if ([note.name isEqualToString:UISceneWillDeactivateNotification]) {
                RememberNotesKeyboard(scene);
                RefreshImmediately();
            } else {
                InstallNotesSnapshotArtwork(scene);
            }
            if (scene) [snapshotScenes addObject:scene];
        }];
    }
    for (NSNotificationName name in @[UISceneWillEnterForegroundNotification, UISceneDidActivateNotification]) {
        [center addObserverForName:name object:nil queue:main usingBlock:^(NSNotification *note) {
            UIScene *scene = [note.object isKindOfClass:UIScene.class] ? note.object : nil;
            if (scene) [snapshotScenes removeObject:scene];
            RemoveNotesSnapshotArtwork(scene);
            ResumeKeyboardPainting();
        }];
    }
}

void InitializeSnapshots(void) {
    snapshotScenes = [NSHashTable weakObjectsHashTable];
    notesSnapshots = [NSMapTable weakToStrongObjectsMapTable];
    ObserveSnapshotLifecycle();
}
