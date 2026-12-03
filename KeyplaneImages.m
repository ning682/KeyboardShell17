#import "KeyboardShell.h"
#import <QuartzCore/QuartzCore.h>

@interface KSKKeyplaneImageBinding : NSObject
@property (nonatomic, weak) UIImageView *view;
@property (nonatomic, strong) UIImage *originalImage;
@property (nonatomic, strong) UIImage *appliedImage;
- (void)displayImage:(UIImage *)image;
- (void)takeOverImageFrom:(KSKKeyplaneImageBinding *)previous;
- (void)restoreImage;
@end

@implementation KSKKeyplaneImageBinding
- (void)displayImage:(UIImage *)image {
    UIImageView *view = _view;
    if (!view || !image) return;
    if (view.image != _appliedImage) _originalImage = view.image;
    _appliedImage = image;
    if (view.image != image) view.image = image;
}

- (void)restoreImage {
    UIImageView *view = _view;
    if (_appliedImage && view.image == _appliedImage) view.image = _originalImage;
    _appliedImage = nil;
    _originalImage = nil;
}

- (void)takeOverImageFrom:(KSKKeyplaneImageBinding *)previous {
    UIImageView *view = _view;
    if (!view || previous.view != view) return;
    if (view.image == previous.appliedImage) {
        _originalImage = previous.originalImage;
        _appliedImage = previous.appliedImage;
    }
    previous.originalImage = nil;
    previous.appliedImage = nil;
}
@end

@interface KSKKeyplaneImages ()
@property (nonatomic, strong) KSKKeyplaneImageBinding *background;
@property (nonatomic, strong) KSKKeyplaneImageBinding *keyCaps;
@property (nonatomic, strong) KSKKeyplaneImageBinding *borders;
@property (nonatomic) CGRect frame;
@property (nonatomic) CGPoint artworkOffset;
@property (nonatomic) CGFloat scale;
@property (nonatomic, strong) UIGraphicsImageRenderer *renderer;
@property (nonatomic, strong) UIImage *normalImage;
@property (nonatomic, strong) UIImage *shownImage;
@property (nonatomic, strong) UIImage *transparentImage;
@end

static BOOL FullKeyplaneImageFrame(CGRect frame, CGRect keys) {
    if (CGRectIsEmpty(frame) || CGRectIsEmpty(keys)) return NO;
    return CGRectContainsRect(CGRectInset(frame, -2, -2), keys) &&
        CGRectContainsRect(CGRectInset(keys, -18, -18), frame);
}

static UIImageView *NativeImageView(UIView *plane, const char *field) {
    UIView *bucket = ObjectField(plane, field);
    if (!Instance(bucket, @"UIKBSplitImageView") || ![bucket isDescendantOfView:plane]) return nil;
    UIImageView *left = ObjectField(bucket, "_splitLeft");
    UIImageView *right = ObjectField(bucket, "_splitRight");
    if (([left isKindOfClass:UIImageView.class] && Visible(left) && left.image) ||
        ([right isKindOfClass:UIImageView.class] && Visible(right) && right.image)) return nil;
    UIImageView *image = ObjectField(bucket, "_fullView");
    if (![image isKindOfClass:UIImageView.class] || ![image isDescendantOfView:bucket]) return nil;
    return image;
}

static KSKKeyplaneImageBinding *ImageBinding(UIImageView *view) {
    if (!view) return nil;
    KSKKeyplaneImageBinding *binding = [KSKKeyplaneImageBinding new];
    binding.view = view;
    return binding;
}

static void PrepareArtworkForRaster(UIView *view, CGFloat scale) {
    view.contentScaleFactor = scale;
    [view layoutIfNeeded];
    for (UIView *child in view.subviews) PrepareArtworkForRaster(child, scale);
    [view.layer displayIfNeeded];
}

@implementation KSKKeyplaneImages
+ (instancetype)imagesForPlane:(UIView *)plane {
    if (!Instance(plane, @"UIKBKeyplaneView") || !Visible(plane) || plane.layer.mask) return nil;
    UIImageView *background = NativeImageView(plane, "_keyBackgrounds");
    UIImageView *keyCaps = NativeImageView(plane, "_keyCaps");
    UIImageView *borders = NativeImageView(plane, "_keyBorders");
    // In Gaussian mode the rendered keys belong to the foreground key-cap slot.
    CGRect frame = RectInView(KSGGaussianActive(plane.window) ? keyCaps : background,
                             (KSGGaussianActive(plane.window) ? keyCaps : background).bounds, plane);
    if (!Visible(background) || !FullKeyplaneImageFrame(frame, plane.bounds) || !Visible(keyCaps) ||
        background == keyCaps || background == borders || keyCaps == borders ||
        (Visible(ObjectField(plane, "_keyBorders")) && !borders)) return nil;

    KSKKeyplaneImages *images = [self new];
    images.background = ImageBinding(background);
    images.keyCaps = ImageBinding(keyCaps);
    images.borders = ImageBinding(borders);
    images.frame = frame;
    images.scale = MIN(3, MAX(1, plane.window.screen.scale));
    return images;
}

- (BOOL)matches:(KSKKeyplaneImages *)other {
    return other && self.background.view == other.background.view && self.keyCaps.view == other.keyCaps.view &&
        self.borders.view == other.borders.view && CGRectEqualToRect(self.frame, other.frame) && self.scale == other.scale;
}

- (BOOL)isAttachedToPlane:(UIView *)plane {
    return plane && Visible(self.background.view) && Visible(self.keyCaps.view) &&
        [self.background.view isDescendantOfView:plane] && [self.keyCaps.view isDescendantOfView:plane];
}

- (BOOL)renderArtwork:(UIView *)artwork fromPlane:(UIView *)plane {
    if (!artwork || !self.background.view.image || !self.keyCaps.view.image) return NO;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = self.scale;
    format.opaque = NO;
    self.renderer = [[UIGraphicsImageRenderer alloc] initWithSize:self.frame.size format:format];
    CGPoint offset = CGPointMake(CGRectGetMinX(plane.bounds) - CGRectGetMinX(self.frame),
                                 CGRectGetMinY(plane.bounds) - CGRectGetMinY(self.frame));
    self.artworkOffset = offset;
    PrepareArtworkForRaster(artwork, self.scale);
    self.normalImage = [self.renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextTranslateCTM(context.CGContext, offset.x, offset.y);
        [artwork.layer renderInContext:context.CGContext];
    }];
    UIGraphicsImageRendererFormat *clearFormat = [UIGraphicsImageRendererFormat defaultFormat];
    clearFormat.opaque = NO;
    clearFormat.scale = 1;
    UIGraphicsImageRenderer *clear = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1, 1) format:clearFormat];
    self.transparentImage = [clear imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextClearRect(context.CGContext, CGRectMake(0, 0, 1, 1));
    }];
    self.shownImage = self.normalImage;
    return self.normalImage && self.transparentImage;
}

- (void)installReplacing:(KSKKeyplaneImages *)previous {
    [self.background takeOverImageFrom:previous.background];
    [self.keyCaps takeOverImageFrom:previous.keyCaps];
    [self.borders takeOverImageFrom:previous.borders];
    [self refreshImages];
}

- (void)displayPressedCap:(UIView *)cap {
    if (!self.normalImage) return;
    if (cap) {
        CGPoint origin = cap.frame.origin;
        CGPoint offset = self.artworkOffset;
        self.shownImage = [self.renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [self.normalImage drawAtPoint:CGPointZero];
            CGContextTranslateCTM(context.CGContext, origin.x + offset.x, origin.y + offset.y);
            [cap.layer renderInContext:context.CGContext];
        }] ?: self.normalImage;
    } else self.shownImage = self.normalImage;
    [self refreshImages];
}

- (void)refreshImages {
    if (!self.shownImage || !self.background.view || !self.keyCaps.view) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (KSGGaussianActive(self.keyCaps.view.window)) {
        [self.background displayImage:self.transparentImage];
        [self.keyCaps displayImage:self.shownImage];
    } else {
        [self.background displayImage:self.shownImage];
        [self.keyCaps displayImage:self.transparentImage];
    }
    if (self.borders.view.image) [self.borders displayImage:self.transparentImage];
    [CATransaction commit];
}

- (void)restoreImages {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self.background restoreImage];
    [self.keyCaps restoreImage];
    [self.borders restoreImage];
    [CATransaction commit];
}

- (void)dealloc { [self restoreImages]; }
@end
