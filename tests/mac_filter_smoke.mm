// Real macOS OpenGL smoke test for the exact implementation used by iOS.
// This synthetic, non-face input tests rendering, not face/beauty quality.
#import <AppKit/AppKit.h>
#import <OpenGL/OpenGL.h>
#import <OpenGL/gl.h>
#import <CommonCrypto/CommonDigest.h>
#include "FilterPipeline.hpp"
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <numeric>

static NSString* SHA256(const std::vector<uint8_t>& bytes) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.data(), (CC_LONG)bytes.size(), digest);
    NSMutableString* result = [NSMutableString string];
    for (unsigned char byte : digest) [result appendFormat:@"%02x", byte];
    return result;
}

static bool WriteJSON(NSDictionary* metrics, NSString* directory) {
    NSError* error = nil;
    NSData* data = [NSJSONSerialization dataWithJSONObject:metrics
        options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:&error];
    return data && [data writeToFile:[directory stringByAppendingPathComponent:@"metrics.json"]
        options:NSDataWritingAtomic error:&error];
}

static bool WritePNG(const std::vector<uint8_t>& rgba, int width, int height,
                     NSString* path) {
    NSBitmapImageRep* bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:nullptr pixelsWide:width pixelsHigh:height
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace
        bitmapFormat:NSBitmapFormatAlphaNonpremultiplied
        bytesPerRow:width * 4 bitsPerPixel:32];
    if (!bitmap || !bitmap.bitmapData) return false;
    std::memcpy(bitmap.bitmapData, rgba.data(), rgba.size());
    NSData* data = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return data && [data writeToFile:path atomically:YES];
}

static std::vector<uint8_t> MakeInput(int width, int height) {
    std::vector<uint8_t> rgba((size_t)width * height * 4);
    for (int y = 0; y < height; ++y) for (int x = 0; x < width; ++x) {
        const size_t i = ((size_t)y * width + x) * 4;
        const bool checker = ((x / 7) + (y / 7)) % 2;
        rgba[i] = (uint8_t)(24 + x * 207 / (width - 1));
        rgba[i + 1] = (uint8_t)(24 + y * 207 / (height - 1));
        rgba[i + 2] = checker ? 202 : 39;
        rgba[i + 3] = 255;
        // Asymmetric colored corner markers also make the saved PNG auditable.
        if (x < 22 && y < 18) { rgba[i] = 255; rgba[i + 1] = 0; rgba[i + 2] = 0; }
        if (x > width - 35 && y > height - 27) {
            rgba[i] = 0; rgba[i + 1] = 255; rgba[i + 2] = 255;
        }
    }
    return rgba;
}

static bool ProbeOpenGL(NSMutableDictionary* metrics, std::string& reason) {
    CGLPixelFormatAttribute attributes[] = {
        kCGLPFAAccelerated, kCGLPFAColorSize, (CGLPixelFormatAttribute)24,
        kCGLPFAAlphaSize, (CGLPixelFormatAttribute)8, (CGLPixelFormatAttribute)0};
    CGLPixelFormatObj format = nullptr;
    CGLContextObj context = nullptr;
    GLint count = 0;
    CGLError error = CGLChoosePixelFormat(attributes, &format, &count);
    if (error == kCGLNoError && format && count > 0)
        error = CGLCreateContext(format, nullptr, &context);
    if (format) CGLReleasePixelFormat(format);
    if (error != kCGLNoError || !context) {
        if (context) CGLReleaseContext(context);
        reason = std::string("Accelerated OpenGL context unavailable: ") + CGLErrorString(error);
        return false;
    }
    error = CGLSetCurrentContext(context);
    const GLubyte* renderer = error == kCGLNoError ? glGetString(GL_RENDERER) : nullptr;
    const GLubyte* version = error == kCGLNoError ? glGetString(GL_VERSION) : nullptr;
    const bool ready = renderer && version;
    if (renderer) metrics[@"probe_renderer"] = [NSString stringWithUTF8String:(const char*)renderer];
    if (version) metrics[@"probe_opengl_version"] = [NSString stringWithUTF8String:(const char*)version];
    CGLSetCurrentContext(nullptr);
    CGLReleaseContext(context);
    if (!ready) reason = "Accelerated OpenGL context has no renderer/version.";
    return ready;
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc != 3) {
            std::fprintf(stderr, "Usage: mac_filter_smoke RESOURCE_ROOT OUTPUT_DIRECTORY\n");
            return 2;
        }
        [NSApplication sharedApplication];
        NSString* outputDirectory = [NSString stringWithUTF8String:argv[2]];
        NSError* directoryError = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:outputDirectory
                withIntermediateDirectories:YES attributes:nil error:&directoryError]) return 2;
        NSMutableDictionary* metrics = [@{
            @"status": @"in_progress", @"test": @"GPUPixel v1.3.1 shared iOS pipeline",
            @"input": @"synthetic non-face RGBA gradient/checkerboard/corner markers",
            @"backend": @"official GPUPixel macOS framework / OpenGL",
            @"scope": @"rendering only; no face quality or physical iPhone validation",
            @"width": @256, @"height": @192, @"preset": @1, @"strength": @1
        } mutableCopy];
        WriteJSON(metrics, outputDirectory);
        auto finish = [&](NSString* status, const std::string& reason, int code) {
            metrics[@"status"] = status;
            if (!reason.empty()) metrics[@"reason"] = [NSString stringWithUTF8String:reason.c_str()];
            if (!WriteJSON(metrics, outputDirectory)) {
                std::fprintf(stderr, "Cannot write actual test metrics.\n");
                return 2;
            }
            std::printf("GPU smoke: %s%s%s\n", status.UTF8String,
                        reason.empty() ? "" : ": ", reason.c_str());
            return code;
        };
        std::string error;
        if (!ProbeOpenGL(metrics, error)) return finish(@"unavailable", error, 77);
        constexpr int width = 256, height = 192;
        const auto input = MakeInput(width, height);
        metrics[@"input_sha256"] = SHA256(input);
        if (!WritePNG(input, width, height, [outputDirectory stringByAppendingPathComponent:@"before.png"]))
            return finish(@"failed", "Cannot write before.png.", 1);

        const auto original = GPUDemo::RenderRGBA(width, height, input, 1, 0, argv[1], error);
        metrics[@"strength_zero_exact_copy"] = @(error.empty() && original == input);
        if (!error.empty() || original != input)
            return finish(@"failed", "Strength zero was not an exact input copy: " + error, 1);

        const auto after = GPUDemo::RenderRGBA(width, height, input, 1, 1, argv[1], error);
        metrics[@"output_byte_count"] = @(after.size());
        metrics[@"expected_byte_count"] = @(input.size());
        if (!error.empty() || after.size() != input.size())
            return finish(@"failed", "GPU render failed or output dimensions/byte count differ: " + error, 1);
        metrics[@"output_sha256"] = SHA256(after);
        if (!WritePNG(after, width, height, [outputDirectory stringByAppendingPathComponent:@"after.png"]))
            return finish(@"failed", "Cannot write after.png.", 1);

        size_t changedPixels = 0, nonBlackPixels = 0, nonZeroAlpha = 0;
        unsigned alphaMin = 255, alphaMax = 0;
        uint64_t rgbDifference = 0, rgbSum = 0;
        for (size_t i = 0; i < after.size(); i += 4) {
            bool changed = false, nonBlack = false;
            for (int channel = 0; channel < 3; ++channel) {
                const int difference = std::abs((int)after[i + channel] - (int)input[i + channel]);
                rgbDifference += difference;
                rgbSum += after[i + channel];
                changed |= difference != 0;
                nonBlack |= after[i + channel] != 0;
            }
            changedPixels += changed;
            nonBlackPixels += nonBlack;
            nonZeroAlpha += after[i + 3] > 0;
            alphaMin = std::min(alphaMin, (unsigned)after[i + 3]);
            alphaMax = std::max(alphaMax, (unsigned)after[i + 3]);
        }
        const size_t pixels = (size_t)width * height;
        metrics[@"changed_pixel_count"] = @(changedPixels);
        metrics[@"changed_pixel_fraction"] = @((double)changedPixels / pixels);
        metrics[@"mean_absolute_rgb_change"] = @((double)rgbDifference / (pixels * 3));
        metrics[@"mean_output_rgb"] = @((double)rgbSum / (pixels * 3));
        metrics[@"nonblack_pixel_count"] = @(nonBlackPixels);
        metrics[@"nonzero_alpha_count"] = @(nonZeroAlpha);
        metrics[@"alpha_min"] = @(alphaMin);
        metrics[@"alpha_max"] = @(alphaMax);
        if (changedPixels < pixels / 100 || !nonBlackPixels || nonZeroAlpha != pixels)
            return finish(@"failed", "Output is unchanged, all-black, or has invalid transparent pixels.", 1);

        const auto repeat = GPUDemo::RenderRGBA(width, height, input, 1, 1, argv[1], error);
        const bool repeatExact = error.empty() && repeat == after;
        metrics[@"repeat_sha256"] = SHA256(repeat);
        metrics[@"repeat_exact"] = @(repeatExact);
        if (!repeatExact) return finish(@"failed", "Repeated actual GPU rendering differs: " + error, 1);
        return finish(@"passed", "", 0);
    }
}
