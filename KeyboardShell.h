#pragma once

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdint.h>

typedef NS_ENUM(NSUInteger, KSKRole) {
    KSKLetter, KSKControl, KSKSpace, KSKReturn, KSKDelete, KSKShift,
    KSKGlobe, KSKMic, KSKEmoji, KSKFace, KSKOther
};

typedef NS_ENUM(NSUInteger, KSKTone) { KSKRegular, KSKAction, KSKDisabled };

typedef struct {
    uint32_t base, cap, ink, hint, pressed, action, actionPressed, disabled, disabledInk;
} KSKPalette;

@interface KSKKeyboardCanvas : UIView
@end

@interface KSKSlot : NSObject
@property (nonatomic, strong) id key;
@property (nonatomic) CGRect rect;
@property (nonatomic) KSKRole role;
@property (nonatomic) KSKTone tone;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, copy) NSString *digit;
@property (nonatomic, strong) UIView *cap;
@end

@interface KSKKeyplaneImages : NSObject
+ (instancetype)imagesForPlane:(UIView *)plane;
- (BOOL)matches:(KSKKeyplaneImages *)other;
- (BOOL)isAttachedToPlane:(UIView *)plane;
- (BOOL)renderArtwork:(UIView *)artwork fromPlane:(UIView *)plane;
- (void)installReplacing:(KSKKeyplaneImages *)previous;
- (void)displayPressedCap:(UIView *)cap;
- (void)refreshImages;
- (void)restoreImages;
@end

@interface KSKThemeState : NSObject
@property (nonatomic, weak) UIView *plane;
@property (nonatomic, weak) UIView *layout;
@property (nonatomic, strong) id tree;
@property (nonatomic, copy) NSArray<KSKSlot *> *slots;
@property (nonatomic, strong) UIView *atlas;
@property (nonatomic, strong) KSKKeyplaneImages *keyplaneImages;
@property (nonatomic, weak) UIWindow *artworkWindow;
@property (nonatomic) CGRect lastArtworkFrame;
@property (nonatomic, strong) NSHashTable<UIView *> *detachedArt;
@property (nonatomic) KSKPalette palette;
@property (nonatomic, strong) KSKSlot *pressed;
@property (nonatomic) NSUInteger pressVersion;
@property (nonatomic) CFTimeInterval pressStart;
@property (nonatomic, weak) UIView *previewSource;
@property (nonatomic, strong) UIView *previewArtwork;
@property (nonatomic, strong) KSKSlot *previewAnchor;
@property (nonatomic) CFTimeInterval previewAnchorUntil;
@property (nonatomic) NSUInteger previewGeneration;
@property (nonatomic) NSUInteger previewProbeGeneration;
@property (nonatomic, strong) CALayer *previewMask;
@property (nonatomic, strong) CALayer *previousPreviewMask;
@property (nonatomic, weak) id inputOwner;
@property (nonatomic, weak) UIView *keyboardImpl;
@property (nonatomic, weak) UIView *pendingLayout;
@property (nonatomic, weak) UIView *pendingPlane;
@property (nonatomic, weak) id pendingTree;
@property (nonatomic) CFTimeInterval switchUntil;
@property (nonatomic, strong) KSKSlot *heldReturn;
@end

@interface KSKSurfaceTint : NSObject
@property (nonatomic, weak) UIView *view;
@property (nonatomic, strong) UIColor *originalColor;
@property (nonatomic, strong) UIColor *appliedColor;
@end

/* KeyboardViews.m */
extern const NSInteger ArtTag;
extern const KSKPalette Dark;
extern const KSKPalette Light;
id Object(id target, SEL selector);
id ObjectField(id target, const char *name);
BOOL Flag(id target, SEL selector);
NSInteger Integer(id target, SEL selector, NSInteger fallback);
CGRect KeyRect(id target, SEL selector);
NSString *String(id value);
NSString *Name(id object);
BOOL Matches(NSString *text, NSString *pattern);
BOOL Instance(id object, NSString *type);
BOOL IsPlane(UIView *view);
UIView *Ancestor(UIView *view, NSString *type);
BOOL Visible(UIView *view);
NSArray<UIView *> *Subviews(UIView *root, NSUInteger limit);
BOOL IsBackdrop(UIView *view);
KSKPalette Palette(UIView *plane);
UIColor *Color(uint32_t hex, CGFloat alpha);
UIView *Artwork(CGRect frame);
UIView *ArtworkContentView(UIView *host);
void PaintCap(UIView *view, uint32_t fill);
void Label(UIView *parent, CGRect rect, NSString *text, uint32_t ink, CGFloat size,
                  NSTextAlignment alignment, CGFloat opacity);
UIImage *Symbol(NSString *name, CGFloat size);
BOOL TintNativeBackground(UIView *root, KSKPalette palette, BOOL includeRoot);
void ClearNativeBackground(UIView *root);
void PaintBacking(UIView *host, KSKPalette palette, NSMutableSet<UIView *> *seen);
void PaintKeyboardBackdrop(UIView *backdrop, KSKThemeState *state, NSMutableSet<UIView *> *seen);
BOOL CanMask(UIView *view);
void HideArtwork(UIView *view, BOOL hide);
BOOL IsInFront(UIView *view, UIView *other);
BOOL NearbyBacking(UIView *backing, UIView *anchor, BOOL candidate);
BOOL RelatedKeyboardWindows(UIWindow *keyboard, UIWindow *artwork);
BOOL SharesKeyboardScene(UIWindow *first, UIWindow *second);
UIWindow *ArtworkWindow(UIView *view);
UIView *CanvasForWindow(UIWindow *window);
CGRect RectInView(UIView *source, CGRect rect, UIView *target);
CGRect KeyboardSurfaceBounds(UIView *plane, UIView *target);
void RefreshKeyboardOutlines(void);
void RoundKeyboardSnapshot(UIView *surface, UIWindow *window);
void InitializeKeyboardViews(void);
void PruneKeyboardViews(NSSet<UIView *> *seenBackings);

/* Keyplane.m */
KSKThemeState *StateForLayout(UIView *layout);
BOOL IsSecure(UIView *layout, UIView *impl);
NSString *KeyName(id key);
NSUInteger Codepoints(NSString *title);
void DrawCap(KSKSlot *slot, UIView *cap, KSKPalette palette, BOOL pinyin);
void BeginSwitch(KSKThemeState *state);
void RecordReturnPresentation(UIView *layout, BOOL enabled, id label, NSInteger type);
void Reset(KSKThemeState *state);
UIView *KeyboardImpl(UIView *layout);
BOOL IsPinyin(UIView *layout, UIView *impl, NSString *treeName);
UIView *ActivePlane(UIView *layout, NSArray<UIView *> *nodes);
BOOL ActiveMenu(UIView *menu);
void RefreshLayout(UIView *layout, UIView *plane,
                          NSMapTable<UIView *, NSNumber *> *dockStyles);
BOOL Current(KSKThemeState *state);
void RefreshNativeKeyplaneImages(UIView *plane);
KSKSlot *SlotForKey(KSKThemeState *state, id key);
void Press(UIView *view, id key, BOOL touchDown);

/* KeyPreview.m */
void ClearPreview(KSKThemeState *state);
BOOL IsPreviewView(UIView *view);
void UpdateKeyArtwork(UIView *view);
void AnchorPreviewTouch(UIView *layout, NSSet<UITouch *> *touches);
void ProbeKeyPreview(UIView *layout);

/* Dock.m */
void NoteDictationStatus(id owner, BOOL started);
void DockFeedback(UIView *button);
void DockHighlight(UIView *button);
NSUInteger StyleDock(UIView *dock, KSKPalette palette, BOOL active);
void InitializeDock(void);
BOOL RegisterDictationIndicator(UIView *view);
BOOL IsDictationWaveform(UIView *view);
BOOL RenderingDockArtwork(UIView *view);
void PruneDockArtwork(void);
void NoteDockTap(UIView *dock, UIView *button);
UIImageView *VisibleDockGlyph(UIView *button);

/* CandidateBar.m */
BOOL IsCandidateBar(UIView *view);
BOOL IsCandidateBackdrop(UIView *view);
void InitializeCandidates(void);
BOOL RegisterCandidateView(UIView *view);
void DiscoverLiveCandidates(KSKThemeState *state);
CGRect CompactCandidateBounds(UIView *plane, UIView *target);
void RefreshCandidateBars(KSKThemeState *onlyState);

/* Snapshots.m */
extern CFTimeInterval foregroundRebuildUntil;
extern __weak UIWindow *captureWindow;
extern BOOL applicationSnapshotPending;
BOOL PreparingSnapshot(UIWindow *window);
void HookKeyboardSnapshot(NSString *name);
void InitializeSnapshots(void);

/* Unified keyboard Gaussian background */
BOOL KSGGaussianActive(UIWindow *window);
UIColor *KSGKeyboardBackground(UIWindow *window, KSKPalette palette);
void KSGRefreshGaussian(NSMapTable<UIWindow *, UIView *> *frontLayouts,
                         NSMapTable<UIWindow *, UIView *> *frontPlanes);

/* Tweak.m */
extern NSHashTable<UIView *> *docks;
extern NSHashTable<UIView *> *backdrops;
extern NSHashTable<UIView *> *layouts;
extern NSMapTable<UIWindow *, KSKThemeState *> *states;
extern BOOL refreshing;
void RegisterLayout(UIView *layout);
void RefreshImmediately(void);
void QueueRefresh(void);
void Install(Class cls, SEL selector, Method method, IMP replacement);
