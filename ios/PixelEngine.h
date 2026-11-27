#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A still-image bridge to the real, bundled GPUPixel C++ framework.
/// Presets: 0 standard, 1 deliberately exaggerated/low-quality, 2 overexposed,
/// 3 coarse pixels. These are demo presets, not claims about engine quality.
@interface PixelEngine : NSObject
+ (nullable UIImage *)processImage:(UIImage *)input
                            preset:(NSInteger)preset
                          strength:(CGFloat)strength
                             error:(NSError * _Nullable * _Nullable)error;
/// Four explicit 0...1 controls; face reshape uses real detected landmarks.
/// A missing/invalid face is an error when slim or eye is nonzero.
+ (nullable UIImage *)processImage:(UIImage *)input
                              slim:(CGFloat)slim
                               eye:(CGFloat)eye
                         smoothing:(CGFloat)smoothing
                         whitening:(CGFloat)whitening
                             error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
