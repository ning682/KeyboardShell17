#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

@implementation KSKSlot
@end

static char atlasAssociation, returnAssociation;

void RecordReturnPresentation(UIView *layout, BOOL enabled, id label, NSInteger type) {
    objc_setAssociatedObject(layout, &returnAssociation, @[@(type), @(enabled), String(label)],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

KSKThemeState *StateForLayout(UIView *layout) {
    KSKThemeState *state = layout.window ? [states objectForKey:layout.window] : nil;
    return state.layout == layout ? state : nil;
}

BOOL IsSecure(UIView *layout, UIView *impl) {
    id traits = Object(impl, @selector(textInputTraits)) ?: Object(impl, @selector(_textInputTraits));
    return Flag(impl, @selector(isSecureTextEntry)) || Flag(traits, @selector(isSecureTextEntry)) ||
           Flag(traits, @selector(isDevicePasscodeEntry)) ||
           Matches(String(Object(layout, @selector(keyboardName))), @"passcode|password|secure");
}

NSString *KeyName(id key) {
    return String(Object(key, @selector(name)));
}

static NSString *NormalizedName(id key) {
    NSString *name = KeyName(key).lowercaseString;
    return [name stringByReplacingOccurrencesOfString:@"[^a-z0-9]" withString:@""
                                              options:NSRegularExpressionSearch range:NSMakeRange(0, name.length)];
}

static BOOL IsSwitch(id key, NSString *name) {
    return Flag(key, @selector(modifiesKeyplane)) ||
        Matches(name, @"planeswitch|keyboardswitch|inputmodeswitch|^modekey$|^alphabetkey$|^numberskey$");
}

NSUInteger Codepoints(NSString *title) {
    return [title lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4;
}

static NSString *KeyTitle(id key, NSString *name) {
    NSString *display = String(Object(key, @selector(displayString)));
    NSString *cached = String(Object(key, @selector(cacheDisplayString)));
    NSString *represented = String(Object(key, @selector(representedString)));
    NSArray<NSString *> *labels = @[display, cached, represented];
    NSString *label = @"", *colon = @"";
    for (NSString *item in labels) {
        NSString *candidate = [item stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!colon.length && Matches(candidate, @"^[:：]$")) colon = candidate;
        if (!label.length && candidate.length && Codepoints(candidate) <= 8 &&
            !Matches(candidate, @"[[:cntrl:]\uE000-\uF8FF]")) label = candidate;
    }
    if (colon.length && (!label.length || Matches(label, @"^[:：︓∶꞉]$") ||
                         Matches(represented, @"^[:：]$"))) return colon;
    if (IsSwitch(key, name) || Matches(name, @"^more(key)?$")) {
        if (label.length && !Matches(label, @"^(more|mode|numbers|symbols|alphabet|letters)(key)?$"))
            return label;
        if (Matches(name, @"more|number|numeric|123")) return @"123";
        if (Matches(name, @"alphabet|letter|qwerty|abc")) return @"ABC";
        if (Matches(name, @"symbol|punctuation")) return @"#+=";
    }
    if (label.length) return label;
    if (Matches(name, @"^(c?colon|colonsign|colonsymbol|fullwidthcolon)(key)?$"))
        return [name hasPrefix:@"fullwidth"] ? @"：" : @":";
    if (Matches(name, @"^(yen|yensign|yuan|yuansign|cny)(key)?$")) return @"¥";
    if (Matches(name, @"^((left|open|opening)(double)?quot(e|ation)|(double)?quot(e|ation)(left|open|opening))(key)?$")) return @"“";
    if (Matches(name, @"^((right|close|closing)(double)?quot(e|ation)|(double)?quot(e|ation)(right|close|closing))(key)?$")) return @"”";
    return Matches(name, @"^[a-z0-9]$") ? KeyName(key) : @"";
}

static KSKRole KeyRole(id key, NSString *name, NSString *title) {
    if (Matches(name, @"delete|backspace")) return KSKDelete;
    if (Matches(name, @"space")) return KSKSpace;
    if (Matches(name, @"return|(^|kb|key)enter(key|$)")) return KSKReturn;
    if (Matches(name, @"shift") || Flag(key, @selector(behavesAsShiftKey))) return KSKShift;
    if (Matches(name, @"emoji|smiley")) return KSKEmoji;
    if (Matches(name, @"international|globe|inputmode")) return KSKGlobe;
    if (Matches(name, @"dictat|microphone|voiceinput|^voice(key)?$") ||
        Matches(title, @"^(dictate|dictation|mic|听写|聽寫|语音|語音|🎤|🎙)️?$")) return KSKMic;
    if (Matches(title, @"^(emoji|表情|表情符号|☺|😀|🙂)️?$")) return KSKEmoji;
    NSString *represented = String(Object(key, @selector(representedString)));
    if ([represented isEqualToString:@"\n"] || [represented isEqualToString:@"\r"] ||
        Matches(title, @"^(send|发送|搜寻|搜索|换行|回车|return)$")) return KSKReturn;
    if (Matches(represented, @"^[ \u00A0]+$") || Matches(title, @"^(space|空格|空白)$")) return KSKSpace;
    if (IsSwitch(key, name) || Flag(key, @selector(isControlKey)) ||
        Matches(name, @"more|numbers|symbol|letters|alphabet") ||
        [@[@"123", @"ABC", @"符号", @"字母", @"数字", @"#+=", @"=\\<"] containsObject:title.uppercaseString])
        return KSKControl;
    return KSKLetter;
}

static void Face(UIView *cap, uint32_t ink) {
    CGFloat width = CGRectGetWidth(cap.bounds), height = CGRectGetHeight(cap.bounds);
    CGFloat scale = MIN(1, MIN(width, height) / 30);
    CGFloat left = (width - 22 * scale) / 2, top = (height - 17 * scale) / 2;
    CGPoint eye[] = {{0,8}, {3.7,1}, {5.2,1}, {9,8}, {6.9,8}, {4.45,3.8}, {2.1,8}};
    UIBezierPath *path = [UIBezierPath bezierPathWithRect:CGRectMake(left + 6.4 * scale,
        top + 13 * scale, 8.7 * scale, 2.1 * scale)];
    for (NSUInteger side = 0; side < 2; side++) {
        for (NSUInteger i = 0; i < sizeof(eye) / sizeof(eye[0]); i++) {
            CGPoint p = CGPointMake(left + (eye[i].x + 12.5 * side) * scale, top + eye[i].y * scale);
            if (i == 0) [path moveToPoint:p];
            else [path addLineToPoint:p];
        }
        [path closePath];
    }
    CAShapeLayer *mark = [CAShapeLayer layer];
    mark.frame = cap.bounds;
    mark.path = path.CGPath;
    mark.fillColor = Color(ink, 1).CGColor;
    [cap.layer addSublayer:mark];
}

static uint32_t CapFill(KSKTone tone, KSKPalette palette, BOOL pressed) {
    switch (tone) {
        case KSKDisabled: return palette.disabled;
        case KSKAction: return pressed ? palette.actionPressed : palette.action;
        case KSKRegular: return pressed ? palette.pressed : palette.cap;
    }
    return palette.cap;
}

void DrawCap(KSKSlot *slot, UIView *cap, KSKPalette palette, BOOL pinyin) {
    PaintCap(cap, CapFill(slot.tone, palette, NO));
    uint32_t ink = slot.tone == KSKDisabled ? palette.disabledInk : slot.tone == KSKAction ? 0xFFFFFF : palette.ink;
    CGFloat width = CGRectGetWidth(cap.bounds), height = CGRectGetHeight(cap.bounds);
    if (slot.role == KSKSpace) {
        if (pinyin) Label(cap, CGRectMake(width - 23, height - 20, 16, 15),
                          @"拼", palette.hint, 12.5, NSTextAlignmentRight, 0.55);
        return;
    }
    if (slot.role == KSKFace) {
        Face(cap, palette.ink);
        return;
    }
    UIImage *symbol = slot.symbol ? Symbol(slot.symbol, 20) : nil;
    if (symbol) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:symbol];
        icon.frame = CGRectMake((width - 24) / 2, (height - 24) / 2, 24, 24);
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.image = [symbol imageWithTintColor:Color(ink, 1) renderingMode:UIImageRenderingModeAlwaysOriginal];
        [cap addSubview:icon];
        return;
    }
    if (Matches(slot.title, @"^[:：]$")) {
        CGFloat size = MIN(3.1, width * 0.10);
        for (NSInteger line = -1; line <= 1; line += 2) {
            UIView *dot = Artwork(CGRectMake((width - size) / 2, (height - size) / 2 + line * 3.25, size, size));
            dot.backgroundColor = Color(ink, 1);
            dot.layer.cornerRadius = size / 2;
            [cap addSubview:dot];
        }
        return;
    }
    if (slot.digit && height >= 27) {
        Label(cap, CGRectMake(width - 17, 3, 13, 11), slot.digit, palette.hint, 9, NSTextAlignmentRight, 0.78);
    }
    NSUInteger count = Codepoints(slot.title);
    CGFloat size = count > 1 ? MIN(16, width / count) : MIN(24, height * 0.55);
    Label(cap, CGRectMake(1, 0, width - 2, height), slot.title, ink, size, NSTextAlignmentCenter, 1);
}

static void EndPress(KSKThemeState *state) {
    state.pressVersion++;
    if (state.pressed) {
        state.pressed.cap.backgroundColor = Color(CapFill(state.pressed.tone, state.palette, NO), 1);
        [state.keyplaneImages displayPressedCap:nil];
    }
    state.pressed = nil;
}

void BeginSwitch(KSKThemeState *state) {
    if (!state.atlas || !state.artworkWindow || CACurrentMediaTime() < state.switchUntil) return;
    state.heldReturn = nil;
    for (KSKSlot *slot in state.slots) {
        if (slot.role == KSKReturn) { state.heldReturn = slot; break; }
    }
    const NSTimeInterval settle = 0.35;
    state.switchUntil = CACurrentMediaTime() + settle;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(settle * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ QueueRefresh(); });
}

static void RemoveAtlas(KSKThemeState *state) {
    ClearPreview(state);
    [state.keyplaneImages restoreImages];
    state.keyplaneImages = nil;
    EndPress(state);
    for (UIView *view in state.detachedArt.allObjects) HideArtwork(view, NO);
    [state.detachedArt removeAllObjects];
    [state.atlas removeFromSuperview];
    state.atlas = nil;
    state.plane = nil;
    state.tree = nil;
    state.slots = nil;
}

void Reset(KSKThemeState *state) {
    RemoveAtlas(state);
    state.layout = nil;
    state.artworkWindow = nil;
    state.lastArtworkFrame = CGRectNull;
    state.previewAnchor = nil;
    state.previewAnchorUntil = 0;
    state.inputOwner = nil;
    state.keyboardImpl = nil;
    state.pendingLayout = nil;
    state.pendingPlane = nil;
    state.pendingTree = nil;
    state.heldReturn = nil;
    state.switchUntil = 0;
}

@implementation KSKThemeState
- (void)dealloc {
    if (_previewMask && _previewSource.layer.mask == _previewMask)
        _previewSource.layer.mask = _previousPreviewMask;
    [_previewArtwork removeFromSuperview];
    [_keyplaneImages restoreImages];
    for (UIView *view in _detachedArt.allObjects) HideArtwork(view, NO);
    [_atlas removeFromSuperview];
}
@end

static BOOL SameSlot(CGRect a, CGRect b) {
    CGRect overlap = CGRectIntersection(a, b);
    return !CGRectIsNull(overlap) &&
        CGRectGetWidth(overlap) > 0.68 * MIN(CGRectGetWidth(a), CGRectGetWidth(b)) &&
        CGRectGetHeight(overlap) > 0.68 * MIN(CGRectGetHeight(a), CGRectGetHeight(b));
}

UIView *KeyboardImpl(UIView *layout) {
    UIView *impl = Ancestor(layout, @"UIKeyboardImpl");
    if (impl) return impl;
    UIView *active = Object(NSClassFromString(@"UIKeyboardImpl"), @selector(activeInstance));
    return [active isKindOfClass:UIView.class] && active.window == layout.window ? active : nil;
}

static void StyleReturn(KSKSlot *slot, UIView *layout, UIView *impl) {
    id traits = Object(impl, @selector(textInputTraits)) ?: Object(impl, @selector(_textInputTraits));
    NSArray *presentation = objc_getAssociatedObject(layout, &returnAssociation);
    NSInteger type = Integer(impl, @selector(returnKeyType), Integer(traits, @selector(returnKeyType), -1));
    if (type < 0 && presentation) type = [presentation[0] integerValue];
    if (type < 0 && Matches(slot.title, @"^(send|发送|傳送|发送消息)$")) type = UIReturnKeySend;
    if (type < 0 && Matches(slot.title, @"^(search|搜索|搜寻|搜尋)$")) type = UIReturnKeySearch;

    BOOL enabled = YES;
    if ([impl respondsToSelector:@selector(returnKeyEnabled)]) enabled = Flag(impl, @selector(returnKeyEnabled));
    else if ([impl respondsToSelector:@selector(isReturnKeyEnabled)]) enabled = Flag(impl, @selector(isReturnKeyEnabled));
    else if (presentation) enabled = [presentation[1] boolValue];
    else if (Flag(traits, @selector(enablesReturnKeyAutomatically))) {
        id input = Object(impl, @selector(inputDelegate));
        if ([input respondsToSelector:@selector(hasText)]) enabled = Flag(input, @selector(hasText));
    }

    slot.tone = !enabled ? KSKDisabled : type > UIReturnKeyDefault ? KSKAction : KSKRegular;
    if (type <= UIReturnKeyDefault) {
        slot.symbol = @"return";
        slot.title = @"↵";
    } else if (type == UIReturnKeySend) {
        slot.symbol = @"arrow.up";
        slot.title = @"↑";
    } else if (type == UIReturnKeySearch) {
        slot.symbol = @"magnifyingglass";
        slot.title = @"搜索";
    } else {
        NSString *display = String(Object(impl, @selector(returnKeyDisplayName)));
        if (!display.length && presentation) display = String(presentation[2]);
        if (display.length && Codepoints(display) <= 12) slot.title = display;
        if (!slot.title.length) {
            slot.symbol = @"return";
            slot.title = @"↵";
        }
    }
}

BOOL IsPinyin(UIView *layout, UIView *impl, NSString *treeName) {
    id mode = Object(impl, @selector(currentInputMode)) ?: Object(impl, @selector(inputMode));
    NSString *text = [@[treeName, String(Object(layout, @selector(keyboardName))),
                        String(Object(mode, @selector(identifier))), String(Object(mode, @selector(normalizedIdentifier)))]
                       componentsJoinedByString:@" "];
    return Matches(text, @"pinyin|拼音");
}

static NSArray<KSKSlot *> *ReadSlots(UIView *plane, id tree) {
    NSArray *keys = Object(tree, @selector(keysExcludingEmptyKeys));
    if (![keys isKindOfClass:NSArray.class] || keys.count < 9) keys = Object(tree, @selector(keysOrderedByPosition));
    if (![keys isKindOfClass:NSArray.class] || keys.count < 9 || keys.count > 72) return nil;

    NSMutableArray<KSKSlot *> *slots = [NSMutableArray array];
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSHashTableObjectPointerPersonality];
    for (id key in keys) {
        if ([seen containsObject:key] || Flag(key, @selector(ghost))) continue;
        [seen addObject:key];
        CGRect rect = KeyRect(key, @selector(paddedFrame));
        if (CGRectIsEmpty(rect) || !CGRectContainsRect(CGRectInset(plane.bounds, -2, -2), rect))
            rect = KeyRect(key, @selector(frame));
        if (CGRectIsEmpty(rect)) continue;
        rect = CGRectIntersection(plane.bounds, rect);
        CGFloat height = CGRectGetHeight(rect);
        if (CGRectIsEmpty(rect) || CGRectGetWidth(rect) < 10 || height < 16 || height > 112) continue;
        KSKSlot *slot = [KSKSlot new];
        slot.key = key;
        slot.rect = rect;
        NSString *name = NormalizedName(key);
        slot.title = KeyTitle(key, name);
        slot.role = KeyRole(key, name, slot.title);
        [slots addObject:slot];
    }
    return slots.count >= 9 ? slots : nil;
}

static BOOL IsNineKey(NSArray<KSKSlot *> *slots, NSString *treeName, BOOL pinyin) {
    if (!pinyin || Matches(treeName, @"tenkeynumberplane|numberpad|decimalpad|numbersandpunctuation|symbol|punctuation"))
        return NO;
    if (slots.count >= 23) return NO;
    NSUInteger groups = 0;
    for (KSKSlot *slot in slots)
        if (Matches(slot.title, @"^(abc|def|ghi|jkl|mno|pqrs|tuv|wxyz)$")) groups++;
    return groups >= 5 || Matches(treeName, @"pinyin[-_ ]?(9|10)|tenkey");
}

static NSArray<KSKSlot *> *PlanCaps(NSArray<KSKSlot *> *slots, UIView *plane, UIView *layout, UIView *impl,
                                    id tree, BOOL nine, NSMutableArray<NSValue *> *nativeSlots, NSUInteger dockRoles) {
    KSKSlot *space = nil;
    for (KSKSlot *slot in slots) {
        if (slot.role == KSKSpace && (!space || CGRectGetWidth(slot.rect) > CGRectGetWidth(space.rect))) space = slot;
    }
    BOOL locked = Flag(layout, @selector(isShiftLocked)) || Flag(impl, @selector(isShiftLocked));
    BOOL shifted = Flag(tree, @selector(isShiftKeyplane));
    NSDictionary *digits = @{@"ABC":@"2", @"DEF":@"3", @"GHI":@"4", @"JKL":@"5",
                              @"MNO":@"6", @"PQRS":@"7", @"TUV":@"8", @"WXYZ":@"9"};
    NSMutableArray<KSKSlot *> *art = [NSMutableArray array];
    for (KSKSlot *slot in slots) {
        KSKRole role = slot.role;
        if (role == KSKSpace && slot != space) continue;
        NSString *name = NormalizedName(slot.key);
        BOOL inlineEmoji = NO;
        if (role == KSKEmoji && !(dockRoles & (1u << KSKEmoji))) {
            for (UIView *view in plane.subviews) {
                if (Visible(view) && Object(view, @selector(key)) == slot.key &&
                    SameSlot(slot.rect, [view convertRect:view.bounds toView:plane])) {
                    inlineEmoji = YES;
                    break;
                }
            }
        }
        if (nine && (Matches(slot.title, @"^(\\^[_.-]?\\^|颜文字|顏文字|表情|表情符号|表情符號|☺|🙂)️?$") ||
                     Matches(name, @"facemark|kaomoji|emoticon") || inlineEmoji)) {
            slot.role = KSKFace;
        } else if (inlineEmoji) {
            slot.symbol = @"face.smiling";
            slot.title = @"☺";
        } else if (role == KSKGlobe || role == KSKMic || role == KSKEmoji) {
            if (dockRoles & (1u << role)) continue;
            [nativeSlots addObject:[NSValue valueWithCGRect:slot.rect]];
            continue;
        } else if (role == KSKReturn) {
            StyleReturn(slot, layout, impl);
        } else if (role == KSKDelete) {
            slot.symbol = @"delete.left";
            slot.title = @"⌫";
        } else if (role == KSKShift) {
            slot.symbol = locked ? @"capslock.fill" : shifted ? @"shift.fill" : @"shift";
            slot.title = @"⇧";
        } else if (nine && !IsSwitch(slot.key, name)) {
            NSString *group = String(Object(slot.key, @selector(displayString))).uppercaseString;
            NSString *digit = digits[group];
            if (digit) {
                slot.title = group;
                slot.digit = digit;
                slot.role = KSKLetter;
            }
        }

        if (!slot.title.length && !slot.symbol && slot.role != KSKSpace && slot.role != KSKFace) {
            [nativeSlots addObject:[NSValue valueWithCGRect:slot.rect]];
            continue;
        }
        NSUInteger duplicate = NSNotFound;
        for (NSUInteger i = 0; i < art.count; i++) {
            if (SameSlot(art[i].rect, slot.rect)) { duplicate = i; break; }
        }
        if (duplicate == NSNotFound) [art addObject:slot];
        else if (slot.role == KSKSpace || slot.role == KSKReturn ||
                 (slot.role == KSKControl && IsSwitch(slot.key, name) && art[duplicate].role == KSKLetter))
            art[duplicate] = slot;
    }
    NSIndexSet *duplicates = [nativeSlots indexesOfObjectsPassingTest:^BOOL(NSValue *native, NSUInteger index, BOOL *stop) {
        (void)index;
        (void)stop;
        for (KSKSlot *slot in art)
            if (SameSlot(slot.rect, native.CGRectValue)) return YES;
        return NO;
    }];
    [nativeSlots removeObjectsAtIndexes:duplicates];
    return art;
}

UIView *ActivePlane(UIView *layout, NSArray<UIView *> *nodes) {
    UIView *explicit = Object(layout, @selector(keyplaneView)) ?: Object(layout, @selector(activeKeyplaneView));
    if (IsPlane(explicit) && Visible(explicit) && [explicit isDescendantOfView:layout]) return explicit;
    id tree = Object(layout, @selector(keyplane));
    UIView *chosen = nil;
    for (UIView *view in nodes.reverseObjectEnumerator) {
        if (!IsPlane(view) || !Visible(view)) continue;
        if (!chosen) chosen = view;
        if (tree && Object(view, @selector(keyplane)) == tree) return view;
    }
    return chosen;
}

static BOOL SameCaps(NSArray<KSKSlot *> *a, NSArray<KSKSlot *> *b) {
    if (a.count != b.count) return NO;
    for (NSUInteger i = 0; i < a.count; i++) {
        KSKSlot *x = a[i], *y = b[i];
        if (x.role != y.role || x.tone != y.tone || !CGRectEqualToRect(x.rect, y.rect) ||
            ![x.title isEqualToString:y.title] || (x.symbol != y.symbol && ![x.symbol isEqualToString:y.symbol]) ||
            (x.digit != y.digit && ![x.digit isEqualToString:y.digit])) return NO;
    }
    return YES;
}

static UIView *DockForPlane(UIView *plane) {
    CGRect planeFrame = [plane convertRect:plane.bounds toView:plane.window];
    UIView *best = nil;
    CGFloat gap = 120;
    for (UIView *dock in docks.allObjects) {
        if (dock.window != plane.window || !Visible(dock)) continue;
        CGRect frame = [dock convertRect:dock.bounds toView:dock.window];
        CGFloat distance = fabs(CGRectGetMinY(frame) - CGRectGetMaxY(planeFrame));
        if (fabs(CGRectGetMidX(frame) - CGRectGetMidX(planeFrame)) < 26 && distance < gap) {
            best = dock;
            gap = distance;
        }
    }
    return best;
}

BOOL ActiveMenu(UIView *menu) {
    return Visible(menu) && CGRectGetWidth(menu.bounds) >= 12 && CGRectGetHeight(menu.bounds) >= 12;
}

static BOOL SupportedPlane(UIView *plane, id tree) {
    if (!plane || !tree) return NO;
    CGRect bounds = plane.bounds;
    return !Flag(tree, @selector(isSplit)) && !Flag(plane, @selector(isPasscodeStyle)) &&
        !Matches(KeyName(tree), @"passcode|password|secure|handwriting|emoji") &&
        CGRectGetWidth(bounds) >= 275 && CGRectGetWidth(bounds) <= 460 &&
        CGRectGetHeight(bounds) >= 125 && CGRectGetHeight(bounds) <= 365;
}

static BOOL SameInput(KSKThemeState *state, UIView *layout, UIView *impl, id inputOwner) {
    if (state.inputOwner && inputOwner) return state.inputOwner == inputOwner;
    if (state.keyboardImpl && impl) return state.keyboardImpl == impl;
    return state.layout == layout;
}

void RefreshLayout(UIView *layout, UIView *plane,
                          NSMapTable<UIView *, NSNumber *> *dockStyles) {
    UIWindow *window = layout.window;
    KSKThemeState *state = [states objectForKey:window];
    UIView *impl = KeyboardImpl(layout);
    id inputOwner = Object(impl, @selector(inputDelegate));
    id tree = Object(plane, @selector(keyplane)) ?: Object(layout, @selector(keyplane));
    CGRect bounds = plane ? plane.bounds : CGRectNull;
    if (IsSecure(layout, impl) || Flag(impl, @selector(isTrackpadMode)) || Flag(layout, @selector(isTrackpadMode)) ||
        Flag(tree, @selector(isSplit)) || Flag(plane, @selector(isPasscodeStyle))) {
        Reset(state);
        return;
    }

    BOOL sameInput = SameInput(state, layout, impl, inputOwner);
    BOOL changed = state.atlas && (state.layout != layout || state.plane != plane || state.tree != tree);
    if (changed && sameInput &&
        (state.pendingLayout != layout || state.pendingPlane != plane || state.pendingTree != tree)) {
        state.pendingLayout = layout;
        state.pendingPlane = plane;
        state.pendingTree = tree;
        BeginSwitch(state);
    }
    if (!sameInput || CACurrentMediaTime() >= state.switchUntil) {
        state.heldReturn = nil;
        state.switchUntil = 0;
    }
    if (!SupportedPlane(plane, tree)) {
        Reset(state);
        return;
    }
    KSKKeyplaneImages *images = [KSKKeyplaneImages imagesForPlane:plane];
    if (!images) {
        if (!(sameInput && Current(state) && state.plane == plane && [state.keyplaneImages isAttachedToPlane:plane]))
            Reset(state);
        return;
    }

    NSArray<KSKSlot *> *allSlots = ReadSlots(plane, tree);
    if (!allSlots) {
        Reset(state);
        return;
    }
    KSKPalette palette = Palette(plane);
    UIView *dock = DockForPlane(plane);
    NSUInteger dockRoles = dock ? [[dockStyles objectForKey:dock] unsignedIntegerValue] : 0;
    BOOL pinyin = IsPinyin(layout, impl, KeyName(tree));
    NSMutableArray<NSValue *> *nativeSlots = [NSMutableArray array];
    NSArray<KSKSlot *> *slots = PlanCaps(allSlots, plane, layout, impl, tree, IsNineKey(allSlots, KeyName(tree), pinyin),
                                        nativeSlots, dockRoles);
    if (slots.count < 8 || nativeSlots.count) {
        Reset(state);
        return;
    }
    if (sameInput && state.heldReturn) {
        KSKSlot *action = nil;
        for (KSKSlot *slot in slots) {
            if (slot.role == KSKReturn) { action = slot; break; }
        }
        action.title = state.heldReturn.title;
        action.symbol = state.heldReturn.symbol;
        action.tone = state.heldReturn.tone;
    }
    NSArray *signature = @[@(pinyin), @(palette.base), @(KSGGaussianActive(window)), [NSValue valueWithCGRect:bounds]];
    BOOL unchanged = state.plane == plane && state.tree == tree && [state.keyplaneImages matches:images] &&
        [objc_getAssociatedObject(state.atlas, &atlasAssociation) isEqual:signature] && SameCaps(state.slots, slots);
    NSArray<UIView *> *knownDetached = nil;
    UIView *knownPreview = nil;
    if (!unchanged) {
        UIView *artwork = Artwork(CGRectMake(0, 0, bounds.size.width, bounds.size.height));
        artwork.backgroundColor = KSGKeyboardBackground(window, palette);
        CGFloat scale = CGRectGetWidth(bounds) / 390;
        for (KSKSlot *slot in slots) {
            CGRect rect = CGRectOffset(slot.rect, -bounds.origin.x, -bounds.origin.y);
            rect = CGRectInset(rect, MIN(rect.size.width * 0.12, 1.75 * scale),
                                     MIN(rect.size.height * 0.12, 1.65 * scale));
            slot.cap = Artwork(rect);
            DrawCap(slot, slot.cap, palette, pinyin);
            [artwork addSubview:slot.cap];
        }
        if (![images renderArtwork:artwork fromPlane:plane]) {
            if (!(sameInput && Current(state) && state.plane == plane && [state.keyplaneImages matches:images]))
                Reset(state);
            return;
        }
        knownDetached = state.detachedArt.allObjects;
        knownPreview = state.previewSource;
        [images installReplacing:state.keyplaneImages];
        RemoveAtlas(state);
        if (!state) {
            state = [KSKThemeState new];
            state.detachedArt = [NSHashTable weakObjectsHashTable];
            [states setObject:state forKey:window];
        }
        state.atlas = artwork;
        state.slots = slots;
        state.palette = palette;
        state.keyplaneImages = images;
        objc_setAssociatedObject(artwork, &atlasAssociation, signature, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLog(@"[KeyboardShell17] 0.9.8 native keyplane images, keys=%lu", (unsigned long)slots.count);
    } else {
        for (NSUInteger index = 0; index < slots.count; index++) state.slots[index].key = slots[index].key;
    }
    state.layout = layout;
    state.inputOwner = inputOwner;
    state.keyboardImpl = impl;
    state.pendingLayout = layout;
    state.pendingPlane = plane;
    state.pendingTree = tree;
    state.plane = plane;
    state.tree = tree;
    state.artworkWindow = window;
    state.lastArtworkFrame = RectInView(plane, bounds, window);
    [state.keyplaneImages refreshImages];

    for (UIView *view in knownDetached) UpdateKeyArtwork(view);
    if (knownPreview) UpdateKeyArtwork(knownPreview);
    if (!unchanged) {
        for (UIView *view in Subviews(plane, 100)) {
            if (Matches(Name(view), @"^_?UIKB(KeyView|ContainerKeyView)(Accessibility)?$")) UpdateKeyArtwork(view);
        }
    }
}

BOOL Current(KSKThemeState *state) {
    UIView *plane = state.plane;
    return state.keyplaneImages && Visible(plane) && state.tree &&
        (Object(plane, @selector(keyplane)) ?: Object(state.layout, @selector(keyplane))) == state.tree;
}

void RefreshNativeKeyplaneImages(UIView *plane) {
    KSKThemeState *state = plane.window ? [states objectForKey:plane.window] : nil;
    if (state.plane != plane || !Current(state)) return;
    KSKKeyplaneImages *images = [KSKKeyplaneImages imagesForPlane:plane];
    if ([state.keyplaneImages matches:images]) [state.keyplaneImages refreshImages];
    else QueueRefresh();
}

KSKSlot *SlotForKey(KSKThemeState *state, id key) {
    for (KSKSlot *slot in state.slots)
        if (key == slot.key) return slot;
    return nil;
}

static void ScheduleEnd(KSKThemeState *state, NSTimeInterval seconds) {
    NSUInteger version = ++state.pressVersion;
    __weak KSKThemeState *weakState = state;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        KSKThemeState *live = weakState;
        if (live && live.pressVersion == version)
            [UIView performWithoutAnimation:^{ EndPress(live); }];
    });
}

void Press(UIView *view, id key, BOOL touchDown) {
    UIView *layout = Ancestor(view, @"UIKeyboardLayoutStar");
    KSKThemeState *state = StateForLayout(layout);
    if (!Current(state) || (IsPlane(view) && state.plane != view)) return;
    KSKSlot *slot = SlotForKey(state, key);
    if (!slot || slot.role == KSKFace || slot.tone == KSKDisabled || Matches(slot.title, @"^[¥￥“”\"]+$")) return;
    if (touchDown) {
        if (slot.role == KSKLetter && slot.title.length) {
            state.previewAnchor = slot;
            state.previewAnchorUntil = CACurrentMediaTime() + 0.42;
        } else {
            state.previewAnchor = nil;
            state.previewAnchorUntil = 0;
        }
        if (slot.role == KSKControl &&
            (IsSwitch(key, NormalizedName(key)) ||
             [@[@"123", @"ABC", @"符号", @"字母", @"数字", @"#+="] containsObject:slot.title]))
            BeginSwitch(state);
        if (slot.role == KSKLetter && state.switchUntil > 0) {
            state.switchUntil = 0;
            state.heldReturn = nil;
            QueueRefresh();
        }
        [UIView performWithoutAnimation:^{
            EndPress(state);
            state.pressed = slot;
            state.pressStart = CACurrentMediaTime();
            slot.cap.backgroundColor = Color(CapFill(slot.tone, state.palette, YES), 1);
            [state.keyplaneImages displayPressedCap:slot.cap];
        }];
        ScheduleEnd(state, 0.18);
    } else if (slot == state.pressed) {
        ScheduleEnd(state, MAX(0, 0.076 - (CACurrentMediaTime() - state.pressStart)));
    }
}
