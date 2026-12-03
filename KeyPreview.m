#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

void ClearPreview(KSKThemeState *state) {
    UIView *source = state.previewSource;
    ClearNativeBackground(source);
    if (state.previewMask && source.layer.mask == state.previewMask)
        source.layer.mask = state.previousPreviewMask;
    state.previewMask = nil;
    state.previousPreviewMask = nil;
    [state.previewArtwork removeFromSuperview];
    state.previewArtwork = nil;
    state.previewSource = nil;
    state.previewGeneration++;
}

static void CoverNativePreview(KSKThemeState *state, UIView *view) {
    CALayer *current = view.layer.mask;
    if (state.previewMask && current == state.previewMask) return;
    state.previousPreviewMask = current;
    CALayer *hidden = [CALayer layer];
    hidden.opacity = 0;
    state.previewMask = hidden;
    view.layer.mask = hidden;
}

BOOL IsPreviewView(UIView *view) {
    return Instance(view, @"UIKBBlurredKeyView") || Instance(view, @"UIKBFloatingKeyView") ||
        Matches(Name(view), @"^_?UIKB(BlurredKeyView|FloatingKeyView|KeyPreviewView)(Accessibility)?$");
}

static BOOL PreviewMatches(CGRect frame, CGRect slot) {
    return CGRectGetMinY(frame) < CGRectGetMinY(slot) &&
           fabs(CGRectGetMidX(frame) - CGRectGetMidX(slot)) <= MAX(11, CGRectGetWidth(slot) * 0.56) &&
           fabs(CGRectGetMaxY(frame) - CGRectGetMaxY(slot)) <= 22 &&
           CGRectGetHeight(frame) <= CGRectGetHeight(slot) * 2.9 &&
           CGRectGetWidth(frame) <= CGRectGetWidth(slot) * 2 &&
           CGRectGetMinY(slot) - CGRectGetMinY(frame) >= 15;
}

static BOOL SameArtworkFrame(CGRect frame, CGRect slot) {
    return fabs(CGRectGetMinX(frame) - CGRectGetMinX(slot)) < 8 &&
           fabs(CGRectGetMinY(frame) - CGRectGetMinY(slot)) < 8 &&
           fabs(CGRectGetWidth(frame) - CGRectGetWidth(slot)) < 16 &&
           fabs(CGRectGetHeight(frame) - CGRectGetHeight(slot)) < 16;
}

static id ArtworkKey(UIView *view, UIView *content) {
    id key = Object(view, @selector(key)) ?: Object(content, @selector(key)) ?:
        ObjectField(content, "m_key") ?: ObjectField(view, "m_key");
    if (key) return key;
    for (UIView *child in Subviews(view, 24)) {
        if (child == view || !Instance(child, @"UIKBKeyView")) continue;
        key = Object(child, @selector(key));
        if (key) return key;
    }
    return nil;
}

static KSKSlot *SlotForArtwork(KSKThemeState *state, id key, CGRect frame) {
    KSKSlot *slot = SlotForKey(state, key);
    if (slot && (SameArtworkFrame(frame, slot.rect) || PreviewMatches(frame, slot.rect))) return slot;
    NSString *name = KeyName(key);
    if (name.length) {
        for (KSKSlot *candidate in state.slots) {
            if ([name isEqualToString:KeyName(candidate.key)] &&
                (SameArtworkFrame(frame, candidate.rect) || PreviewMatches(frame, candidate.rect))) return candidate;
        }
    }
    slot = state.pressed;
    if (!key && slot && (SameArtworkFrame(frame, slot.rect) || PreviewMatches(frame, slot.rect))) return slot;
    return nil;
}

static CGRect CharacterPreviewHead(CGRect frame, CGRect key) {
    if (CGRectIsEmpty(frame) || CGRectIsEmpty(key)) return CGRectNull;
    CGFloat height = MIN(CGRectGetMinY(key), CGRectGetMaxY(frame)) - CGRectGetMinY(frame);
    if (height < 10 || height > MAX(80, CGRectGetHeight(key) * 1.65) ||
        CGRectGetWidth(frame) < 18 || CGRectGetWidth(frame) > MAX(94, CGRectGetWidth(key) * 2.8) ||
        fabs(CGRectGetMidX(frame) - CGRectGetMidX(key)) > MAX(29, CGRectGetWidth(key))) return CGRectNull;
    return CGRectMake(frame.origin.x, frame.origin.y, CGRectGetWidth(frame), height);
}

static UIView *NativePreviewBackdrop(UIView *view) {
    id backdrop = ObjectField(view, "_backdropView") ?: Object(view, @selector(backdropView));
    if ([backdrop isKindOfClass:UIView.class] && [backdrop isDescendantOfView:view]) return backdrop;
    for (UIView *child in Subviews(view, 32)) {
        if (child != view && (Instance(child, @"UIKBBackdropView") ||
            Matches(Name(child), @"^_?UIKB(Preview|Key)?BackdropView"))) return child;
    }
    return nil;
}

static KSKSlot *PreviewSlot(KSKThemeState *state, id key, CGRect frame, BOOL knownPreview) {
    if (!knownPreview) return SlotForArtwork(state, key, frame);
    KSKSlot *exact = SlotForKey(state, key);
    if (exact && exact.role == KSKLetter && !CGRectIsEmpty(CharacterPreviewHead(frame, exact.rect))) return exact;
    KSKSlot *anchor = state.previewAnchor;
    if (CACurrentMediaTime() < state.previewAnchorUntil && anchor &&
        (!key || key == anchor.key || [KeyName(key) isEqualToString:KeyName(anchor.key)]) &&
        !CGRectIsEmpty(CharacterPreviewHead(frame, anchor.rect))) return anchor;

    NSString *name = KeyName(key);
    KSKSlot *matched = nil;
    if (!name.length) return nil;
    for (KSKSlot *candidate in state.slots) {
        if (candidate.role != KSKLetter || ![name isEqualToString:KeyName(candidate.key)] ||
            CGRectIsEmpty(CharacterPreviewHead(frame, candidate.rect))) continue;
        if (matched) return nil;
        matched = candidate;
    }
    return matched;
}

static void WatchPreview(KSKThemeState *state, UIView *view) {
    NSUInteger generation = ++state.previewGeneration;
    __weak KSKThemeState *weakState = state;
    __weak UIView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.065 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        KSKThemeState *live = weakState;
        UIView *source = weakView;
        if (!live || live.previewGeneration != generation) return;
        if (!source || !Visible(source) || PreparingSnapshot(source.window)) {
            [UIView performWithoutAnimation:^{ ClearPreview(live); }];
            return;
        }
        CALayer *presentation = source.layer.presentationLayer;
        if (presentation && presentation.opacity <= 0.03) {
            [UIView performWithoutAnimation:^{ ClearPreview(live); }];
            return;
        }
        [UIView performWithoutAnimation:^{ UpdateKeyArtwork(source); }];
        if (live.previewGeneration == generation && live.previewSource == source) WatchPreview(live, source);
    });
}

static BOOL PaintPreviewBackdrop(KSKThemeState *state, UIView *root, UIView *backdrop) {
    if (!Visible(backdrop) || CGRectIsEmpty(backdrop.bounds) ||
        CGRectGetWidth(backdrop.bounds) > 120 || CGRectGetHeight(backdrop.bounds) > 145 ||
        (!backdrop.layer.mask && backdrop.layer.cornerRadius < 5)) return NO;
    UIView *host = ArtworkContentView(backdrop);
    CGRect frame = RectInView(backdrop, backdrop.bounds, host);
    if (!Visible(host) || CGRectIsEmpty(frame)) return NO;
    if (state.previewSource != root || state.previewArtwork.superview != host) {
        ClearPreview(state);
        UIView *material = Artwork(frame);
        if (host == backdrop) material.layer.zPosition = 16;
        [host insertSubview:material atIndex:0];
        state.previewSource = root;
        state.previewArtwork = material;
        WatchPreview(state, root);
        NSLog(@"[KeyboardShell17] 0.9.8 preview themed backdrop %@", Name(backdrop));
    }
    state.previewArtwork.frame = frame;
    state.previewArtwork.layer.cornerRadius = backdrop.layer.cornerRadius;
    state.previewArtwork.backgroundColor = Color(state.palette.base, 1);
    return YES;
}

void UpdateKeyArtwork(UIView *view) {
    if (PreparingSnapshot(view.window)) return;
    BOOL preview = IsPreviewView(view);
    if (!preview && IsPreviewView(view.superview)) {
        UpdateKeyArtwork(view.superview);
        return;
    }
    if (preview && Visible(view) && !Current([states objectForKey:view.window]) && !refreshing)
        RefreshImmediately();
    UIView *content = Object(view, @selector(contentsKeyView));
    for (UIView *layout in layouts.allObjects) {
        KSKThemeState *state = StateForLayout(layout);
        if (!state) continue;
        BOOL recent = state.previewAnchor && CACurrentMediaTime() < state.previewAnchorUntil;
        BOOL candidate = preview || (recent && Instance(view, @"UIKBKeyView"));
        BOOL related = view.window == state.plane.window ||
            (candidate && SharesKeyboardScene(state.plane.window, view.window));
        BOOL scoped = (Current(state) || (candidate && recent && state.keyplaneImages && Visible(state.plane))) &&
            Visible(view) && related && !IsSecure(layout, state.keyboardImpl);
        if (!scoped || ActiveMenu(Object(view, @selector(popupMenu))) || ActiveMenu(Object(content, @selector(popupMenu)))) {
            if (state.previewSource == view) ClearPreview(state);
            continue;
        }

        UIView *owner = Ancestor(view, @"UIKBKeyplaneView") ?: Ancestor(view, @"TUIKeyplaneView");
        if (owner && owner != state.plane) continue;
        CGRect frame = RectInView(view, view.bounds, state.plane);
        id key = ArtworkKey(view, content);
        KSKSlot *slot = PreviewSlot(state, key, frame, candidate);
        UIView *backdrop = preview ? NativePreviewBackdrop(view) : nil;
        if (preview && !slot && backdrop) {
            frame = RectInView(backdrop, backdrop.bounds, state.plane);
            slot = PreviewSlot(state, key, frame, YES);
        }
        if (!slot && !preview) slot = SlotForArtwork(state, key, frame);
        if (!slot) {
            BOOL expandedMaterial = preview && backdrop && (recent || state.previewSource == view) &&
                (owner != state.plane || CGRectGetMinY(frame) < CGRectGetMinY(state.previewAnchor.rect) - 8);
            if (expandedMaterial && PaintPreviewBackdrop(state, view, backdrop)) return;
            if (state.previewSource == view) ClearPreview(state);
            continue;
        }

        BOOL atKey = SameArtworkFrame(frame, slot.rect);
        CGRect upper = CharacterPreviewHead(frame, slot.rect);
        BOOL expanded = !atKey && slot.role == KSKLetter && slot.title.length && !CGRectIsEmpty(upper);
        if (!expanded) {
            if (state.previewSource == view) ClearPreview(state);
            if (!atKey || !CanMask(view)) continue;
            HideArtwork(view, YES);
            [state.detachedArt addObject:view];
            return;
        }

        UIWindow *window = state.artworkWindow;
        CGRect target = RectInView(state.plane, upper, window);
        if (!window || CGRectIsEmpty(target) ||
            !CGRectContainsRect(CGRectInset(window.bounds, -3, -3), target) ||
            (view.window != window && view.window.windowLevel > window.windowLevel)) window = view.window;
        UIView *host = CanvasForWindow(window);
        if (!host) continue;
        target = CGRectIntersection(host.bounds, RectInView(state.plane, upper, host));
        if (CGRectIsEmpty(target) || CGRectGetWidth(target) < 18 || CGRectGetHeight(target) < 10) {
            if (state.previewSource == view) ClearPreview(state);
            continue;
        }
        UILabel *oldLabel = (UILabel *)state.previewArtwork.subviews.firstObject;
        if (state.previewSource != view || state.previewArtwork.superview != host ||
            !CGRectEqualToRect(target, state.previewArtwork.frame) || ![oldLabel.text isEqualToString:slot.title]) {
            ClearPreview(state);
            UIView *bubble = Artwork(target);
            bubble.layer.zPosition = 16;
            PaintCap(bubble, state.palette.base);
            CGFloat width = CGRectGetWidth(target), height = CGRectGetHeight(target);
            CGFloat size = MIN(33, MIN(height * 0.72, (width - 4) / MAX(1, Codepoints(slot.title)) * 1.3));
            Label(bubble, CGRectMake(1, 0, width - 2, height), slot.title, state.palette.ink,
                  size, NSTextAlignmentCenter, 1);
            [host addSubview:bubble];
            state.previewSource = view;
            state.previewArtwork = bubble;
            WatchPreview(state, view);
            NSLog(@"[KeyboardShell17] 0.9.8 canvas preview %@", Name(view));
        }
        CoverNativePreview(state, view);
        return;
    }
    HideArtwork(view, NO);
}

void AnchorPreviewTouch(UIView *layout, NSSet<UITouch *> *touches) {
    if (PreparingSnapshot(layout.window)) return;
    KSKThemeState *state = StateForLayout(layout);
    if (!Current(state) && Visible(layout)) {
        [layouts addObject:layout];
        RefreshImmediately();
        state = StateForLayout(layout);
    }
    if (!Current(state) || IsSecure(layout, state.keyboardImpl)) return;
    if (touches.count != 1) {
        state.previewAnchor = nil;
        state.previewAnchorUntil = 0;
        return;
    }
    UITouch *touch = touches.anyObject;
    if (![touch isKindOfClass:UITouch.class]) return;
    CGPoint point = [touch locationInView:state.plane];
    KSKSlot *only = nil;
    for (KSKSlot *slot in state.slots) {
        if (slot.role != KSKLetter || !slot.title.length ||
            !CGRectContainsPoint(CGRectInset(slot.rect, 2, 2), point)) continue;
        if (only) return;
        only = slot;
    }
    if (!only) {
        state.previewAnchor = nil;
        state.previewAnchorUntil = 0;
        return;
    }
    state.previewAnchor = only;
    state.previewAnchorUntil = CACurrentMediaTime() + 0.42;
}

void ProbeKeyPreview(UIView *layout) {
    KSKThemeState *state = StateForLayout(layout);
    if (!Current(state) || !state.previewAnchor || IsSecure(layout, state.keyboardImpl)) return;
    NSUInteger generation = ++state.previewProbeGeneration;
    __weak UIView *weakLayout = layout;
    __weak KSKThemeState *weakState = state;
    for (NSNumber *delay in @[@0.0, @0.018, @0.060, @0.115]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *liveLayout = weakLayout;
            KSKThemeState *live = weakState;
            if (!liveLayout || !live || live.previewProbeGeneration != generation ||
                StateForLayout(liveLayout) != live || PreparingSnapshot(liveLayout.window) ||
                !Visible(liveLayout) || CACurrentMediaTime() >= live.previewAnchorUntil) return;
            UIWindow *keyboard = ArtworkWindow(liveLayout);
            UIView *root = Ancestor(liveLayout, @"UIInputSetContainerView") ?:
                Ancestor(liveLayout, @"UIInputSetHostView") ?: keyboard;
            if (!root) return;
            NSMutableArray<UIView *> *roots = [NSMutableArray arrayWithObject:root];
            for (UIWindow *peer in keyboard.windowScene.windows) {
                if (peer != keyboard && !peer.hidden && SharesKeyboardScene(keyboard, peer) &&
                    Matches(Name(peer), @"KeyboardWindow|InputUIWindow|TextEffectsWindow"))
                    [roots addObject:peer];
            }
            [UIView performWithoutAnimation:^{
                for (UIView *branch in roots) {
                    for (UIView *candidate in Subviews(branch, 310)) {
                        if (!IsPreviewView(candidate) || !Visible(candidate)) continue;
                        UpdateKeyArtwork(candidate);
                        if (live.previewSource == candidate && live.previewArtwork) {
                            live.previewProbeGeneration++;
                            return;
                        }
                    }
                }
            }];
            if (delay.doubleValue >= 0.11 && !live.previewArtwork) {
                static NSUInteger misses;
                if (misses++ < 4) NSLog(@"[KeyboardShell17] 0.9.8 preview probe no native bubble");
            }
        });
    }
}
