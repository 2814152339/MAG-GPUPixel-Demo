#import "PixelEngine.h"
#include "FilterPipeline.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <exception>
#include <memory>
#include <mutex>
#include <vector>

namespace {
NSString * const PixelEngineErrorDomain = @"GPUPixelDemo.PixelEngine";

UIImage *Fail(NSError **error, NSInteger code, NSString *message) {
    if (error) {
        *error = [NSError errorWithDomain:PixelEngineErrorDomain
                                    code:code
                                userInfo:@{NSLocalizedDescriptionKey: message}];
    }
    return nil;
}

NSString *ResourceRoot() {
    // Release 1.3.1 ships res/ inside the embedded framework. Also allow an
    // app-bundle resource copy, without assuming a developer machine's path.
    NSBundle *app = NSBundle.mainBundle;
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    NSString *frameworkPath = [app.privateFrameworksPath
        stringByAppendingPathComponent:@"gpupixel.framework"];
    NSBundle *frameworkBundle = [NSBundle bundleWithPath:frameworkPath];
    if (frameworkBundle.resourcePath) [roots addObject:frameworkBundle.resourcePath];
    Class helperClass = NSClassFromString(@"GPXObjcHelper");
    if (helperClass) {
        NSString *path = [NSBundle bundleForClass:helperClass].resourcePath;
        if (path) [roots addObject:path];
    }
    if (app.resourcePath) [roots addObject:app.resourcePath];

    NSArray<NSString *> *required = @[@"lookup_gray.png", @"lookup_origin.png",
                                      @"lookup_skin.png", @"lookup_light.png"];
    for (NSString *root in roots) {
        BOOL complete = YES;
        for (NSString *file in required) {
            NSString *path = [[root stringByAppendingPathComponent:@"res"]
                stringByAppendingPathComponent:file];
            if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
                complete = NO;
                break;
            }
        }
        if (complete) return root;
    }
    return nil;
}

UIImage *NormalizedImage(UIImage *input) {
    // Read raw pixel dimensions, then account for all eight UIImage orientations.
    // UIImage drawing applies the rotation/mirror; the result has orientation Up.
    double width = input.CGImage ? CGImageGetWidth(input.CGImage)
                                 : input.size.width * input.scale;
    double height = input.CGImage ? CGImageGetHeight(input.CGImage)
                                  : input.size.height * input.scale;
    if (input.CGImage && (input.imageOrientation == UIImageOrientationLeft ||
                         input.imageOrientation == UIImageOrientationRight ||
                         input.imageOrientation == UIImageOrientationLeftMirrored ||
                         input.imageOrientation == UIImageOrientationRightMirrored)) {
        std::swap(width, height);
    }
    if (!std::isfinite(width) || !std::isfinite(height) || width < 1 || height < 1)
        return nil;
    double ratio = std::min(1.0, 1600.0 / std::max(width, height));
    CGSize size = CGSizeMake(std::max(1.0, std::round(width * ratio)),
                             std::max(1.0, std::round(height * ratio)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    format.opaque = YES;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextSetRGBFillColor(context.CGContext, 1, 1, 1, 1);
        CGContextFillRect(context.CGContext, (CGRect){CGPointZero, size});
        [input drawInRect:(CGRect){CGPointZero, size}];
    }];
}

UIImage *RenderImage(UIImage *input, NSInteger preset, float amount, NSError **error,
                    const GPUDemo::FaceOptions *faceOptions = nullptr) {
    UIImage *normalized = NormalizedImage(input);
    CGImageRef cgInput = normalized.CGImage;
    if (!cgInput) return Fail(error, 3, @"无法读取这张图片。");
    const int width = (int)CGImageGetWidth(cgInput);
    const int height = (int)CGImageGetHeight(cgInput);
    const size_t byteCount = (size_t)width * (size_t)height * 4;
    std::vector<uint8_t> rgba(byteCount);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(rgba.data(), width, height, 8,
        (size_t)width * 4, colorSpace,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    if (!bitmap) return Fail(error, 4, @"无法创建图片像素缓冲区。");
    CGContextDrawImage(bitmap, CGRectMake(0, 0, width, height), cgInput);
    CGContextRelease(bitmap);

    NSString *root = ResourceRoot();
    // Strength zero deliberately bypasses the GPU, so the exact RGBA copy does
    // not require lookup resources. Every nonzero preset uses real GPUPixel.
    if (!root && (amount > 0 || faceOptions))
        return Fail(error, 5, @"GPUPixel 美颜资源缺失：请重新安装完整演示 App。");
    std::string errorText;
    std::vector<uint8_t> rendered = GPUDemo::RenderRGBA(width, height, rgba,
        (int)preset, amount, root ? std::string(root.fileSystemRepresentation) : "",
        errorText, faceOptions);
    if (rendered.size() != byteCount) {
        NSString *detail = [NSString stringWithUTF8String:errorText.c_str()];
        return Fail(error, 6, [@"GPUPixel 处理失败：" stringByAppendingString:
            detail ?: @"未返回有效像素"]);
    }
    // The shared pipeline has already copied SinkRawData's transient pointer.
    const uint8_t *pixels = rendered.data();
    CFDataRef ownedPixels = CFDataCreate(kCFAllocatorDefault, pixels, byteCount);
    if (!ownedPixels) return Fail(error, 13, @"无法复制渲染结果。");
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(ownedPixels);
    CFRelease(ownedPixels);
    if (!provider) return Fail(error, 14, @"无法读取渲染结果缓冲区。");
    CGColorSpaceRef outputSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef cgOutput = CGImageCreate(width, height, 8, 32, (size_t)width * 4,
        outputSpace, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big,
        provider, nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(outputSpace);
    CGDataProviderRelease(provider);
    if (!cgOutput) return Fail(error, 15, @"无法生成渲染结果图片。");
    UIImage *result = [UIImage imageWithCGImage:cgOutput scale:1
                                   orientation:UIImageOrientationUp];
    CGImageRelease(cgOutput);
    return result;
}
} // namespace

@implementation PixelEngine
+ (UIImage *)processImage:(UIImage *)input slim:(CGFloat)slim eye:(CGFloat)eye
                smoothing:(CGFloat)smoothing whitening:(CGFloat)whitening
                    error:(NSError **)error {
    if (error) *error = nil;
    if (!input) return Fail(error, 1, @"请先选择一张图片。");
    const CGFloat values[] = {slim, eye, smoothing, whitening};
    for (CGFloat value : values) {
        if (!std::isfinite((double)value) || value < 0 || value > 1)
            return Fail(error, 2, @"瘦脸、大眼、磨皮和美白参数须在 0 到 1 之间。");
    }
    const GPUDemo::FaceOptions options{(float)slim, (float)eye,
                                       (float)smoothing, (float)whitening};
    @try {
        try {
            // Keep the explicitly labelled low-quality color/pixel demo, but
            // the four face/beauty parameters are controlled by the user's UI.
            return RenderImage(input, 1, 1, error, &options);
        } catch (const std::exception &exception) {
            NSString *detail = [NSString stringWithUTF8String:exception.what()];
            return Fail(error, 16, [@"GPUPixel 处理失败：" stringByAppendingString:
                detail ?: @"未知 C++ 错误"]);
        } catch (...) {
            return Fail(error, 17, @"人脸处理失败，未返回替代滤镜图片。");
        }
    } @catch (NSException *exception) {
        return Fail(error, 18, [@"人脸处理失败：" stringByAppendingString:
            exception.reason ?: @"未知错误"]);
    }
}

+ (UIImage *)processImage:(UIImage *)input preset:(NSInteger)preset
                 strength:(CGFloat)strength error:(NSError **)error {
    if (error) *error = nil;
    if (!input) return Fail(error, 1, @"请先选择一张图片。");
    if (preset < 0 || preset > 3 || !std::isfinite((double)strength))
        return Fail(error, 2, @"演示预设或强度参数无效。");
    const float amount = (float)std::max(0.0, std::min(1.0, (double)strength));
    @try {
        try {
            return RenderImage(input, preset, amount, error);
        } catch (const std::exception &exception) {
            NSString *detail = [NSString stringWithUTF8String:exception.what()];
            return Fail(error, 16, [@"GPUPixel 处理失败：" stringByAppendingString:
                detail ?: @"未知 C++ 错误"]);
        } catch (...) {
            return Fail(error, 17, @"GPUPixel 处理失败，未返回替代滤镜图片。");
        }
    } @catch (NSException *exception) {
        return Fail(error, 18, [@"图片处理失败：" stringByAppendingString:
            exception.reason ?: @"未知错误"]);
    }
}
@end
