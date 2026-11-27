#pragma once

#include <gpupixel/gpupixel.h>
#include <gpupixel/gpupixel_define.h>
#include <gpupixel/face_detector/face_detector.h>
#include <gpupixel/filter/face_reshape_filter.h>
#include <gpupixel/filter/exposure_filter.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <exception>
#include <fstream>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

// Shared by the iOS bridge and the macOS real-OpenGL smoke test. This is the
// only implementation of the demo's effect presets; there is no Core Image
// replacement or simulated GPU output. Build with C++17.
namespace GPUDemo {
inline std::mutex renderMutex;

struct FaceOptions {
    float slim = 0;
    float eye = 0;
    float smoothing = .98f;
    float whitening = .95f;
};

inline std::vector<uint8_t> RenderRGBA(
    int width, int height, const std::vector<uint8_t>& inputRGBA,
    int preset, float strength, const std::string& resourcePath,
    std::string& errorString, const FaceOptions* faceOptions = nullptr) {
    using namespace gpupixel;
    errorString.clear();
    auto fail = [&](const std::string& message) -> std::vector<uint8_t> {
        errorString = message;
        return {};
    };
    if (width < 1 || height < 1 || width > 1600 || height > 1600)
        return fail("Image dimensions must be within 1...1600 pixels.");
    const size_t byteCount = (size_t)width * (size_t)height * 4;
    if (inputRGBA.size() != byteCount)
        return fail("RGBA byte count does not match the image dimensions.");
    if (preset < 0 || preset > 3 || !std::isfinite(strength))
        return fail("Invalid preset or non-finite strength.");
    if (faceOptions) {
        const float values[] = {faceOptions->slim, faceOptions->eye,
                                faceOptions->smoothing, faceOptions->whitening};
        for (float value : values) {
            if (!std::isfinite(value) || value < 0 || value > 1)
                return fail("Face controls must be finite values within 0...1.");
        }
    }
    const float amount = std::max(0.0f, std::min(1.0f, strength));
    // An explicitly disabled effect is an independent, exact input copy.
    if (amount == 0 && !faceOptions) return inputRGBA;

    std::lock_guard<std::mutex> lock(renderMutex);
    try {
        // SourceImage asserts on a missing file, so check all required beauty
        // LUTs before constructing the official filter.
        const char* names[] = {"lookup_gray.png", "lookup_origin.png",
                               "lookup_skin.png", "lookup_light.png"};
        for (const char* name : names) {
            std::ifstream file(resourcePath + "/res/" + name, std::ios::binary);
            if (!file.good()) return fail(std::string("Missing GPUPixel LUT: ") + name);
        }
        GPUPixel::SetResourcePath(resourcePath);
        std::shared_ptr<FaceReshapeFilter> reshape;
        if (faceOptions && (faceOptions->slim > 0 || faceOptions->eye > 0)) {
            const char* models[] = {"face_det.mars_model", "face_align.mars_model"};
            for (const char* name : models) {
                std::ifstream file(resourcePath + "/models/" + name,
                                   std::ios::binary | std::ios::ate);
                if (!file.good() || file.tellg() <= 0)
                    return fail(std::string("Missing GPUPixel face model: ") + name);
            }
            // Use the actual Mars-backed GPUPixel detector. No Vision points,
            // hand-authored landmarks, cached face, or synthetic AI result.
            auto detector = FaceDetector::Create();
            if (!detector) return fail("GPUPixel face detector initialization failed.");
            std::vector<float> landmarks = detector->Detect(inputRGBA.data(),
                width, height, width * 4, GPUPIXEL_MODE_FMT_PICTURE,
                GPUPIXEL_FRAME_TYPE_RGBA);
            // The public Mars header allows 111 points; the official reshape
            // shader has a fixed 106-point uniform array. Keep its 106-point
            // base layout and never upload the extra makeup points.
            if (landmarks.size() != 106 * 2 && landmarks.size() != 111 * 2)
                return fail("未检测到可靠的单张人脸，请使用清晰的正面人像照片。");
            landmarks.resize(106 * 2);
            float minX = 1, minY = 1, maxX = 0, maxY = 0;
            for (size_t i = 0; i < landmarks.size(); i += 2) {
                const float x = landmarks[i], y = landmarks[i + 1];
                if (!std::isfinite(x) || !std::isfinite(y) ||
                    x < 0 || x > 1 || y < 0 || y > 1)
                    return fail("人脸关键点不可靠，请换一张完整、清晰的正面人像。");
                minX = std::min(minX, x); minY = std::min(minY, y);
                maxX = std::max(maxX, x); maxY = std::max(maxY, y);
            }
            auto pointDistance = [&](int a, int b) {
                return std::hypot(landmarks[a * 2] - landmarks[b * 2],
                                  landmarks[a * 2 + 1] - landmarks[b * 2 + 1]);
            };
            const int warpPairs[][2] = {{3,44},{29,44},{7,45},{25,45},{10,46},
                                        {22,46},{14,49},{18,49},{16,49},
                                        {74,72},{77,75}};
            if (maxX - minX < .03f || maxY - minY < .03f)
                return fail("检测到的人脸太小或关键点退化，无法可靠瘦脸或大眼。");
            for (const auto& pair : warpPairs) {
                if (pointDistance(pair[0], pair[1]) < .0001f)
                    return fail("人脸关键点退化，无法可靠瘦脸或大眼。");
            }
            reshape = FaceReshapeFilter::Create();
            if (!reshape) return fail("GPUPixel face reshape filter initialization failed.");
            reshape->SetFaceLandmarks(landmarks);
            // The UI uses 0...1; map it to the coefficients used by the official
            // demo, rather than passing a destructive full-unit displacement.
            reshape->SetFaceSlimLevel(faceOptions->slim * .12f);
            reshape->SetEyeZoomLevel(faceOptions->eye * .20f);
        }
        auto source = SourceImage::CreateFromBuffer(width, height, 4, inputRGBA.data());
        auto output = SinkRawData::Create();
        auto beauty = BeautyFaceFilter::Create();
        auto saturation = SaturationFilter::Create();
        auto contrast = ContrastFilter::Create();
        if (!source || !output || !beauty || !saturation || !contrast)
            return fail("GPUPixel source, output, or beauty filter initialization failed.");

        float smoothing = 0, whiten = 0, sharpen = 0, saturationValue = 1;
        float contrastValue = 1, exposureValue = 0, blockPixels = 1;
        int colorLevels = 256;
        switch (preset) {
            case 0: // Modest reference preset, separate from deliberate degradation.
                smoothing = .45f * amount; whiten = .20f * amount;
                sharpen = .12f * amount; saturationValue += .06f * amount;
                contrastValue += .02f * amount;
                break;
            case 1: // Intentionally exaggerated, low-quality demonstration preset.
                smoothing = .98f * amount; whiten = .95f * amount;
                saturationValue += 1.0f * amount; contrastValue += .15f * amount;
                blockPixels += 4 * amount;
                colorLevels = (int)std::lround(256 - 244 * amount);
                break;
            case 2:
                smoothing = .55f * amount; whiten = .90f * amount;
                saturationValue += 1.3f * amount; contrastValue += .22f * amount;
                exposureValue = 1.25f * amount;
                break;
            case 3:
                smoothing = .12f * amount; whiten = .08f * amount;
                saturationValue += .35f * amount; contrastValue += .30f * amount;
                blockPixels += 23 * amount;
                colorLevels = (int)std::lround(256 - 250 * amount);
                break;
        }
        if (faceOptions) {
            smoothing = faceOptions->smoothing;
            whiten = faceOptions->whitening;
        }
        beauty->SetBlurAlpha(smoothing);
        beauty->SetWhite(whiten);
        beauty->SetSharpen(sharpen);
        beauty->SetRadius(preset == 1 ? 4 + 4 * amount : 4);
        saturation->setSaturation(saturationValue);
        contrast->setContrast(contrastValue);
        std::shared_ptr<Source> tail = source;
        if (reshape) tail = tail->AddSink(reshape);
        tail = tail->AddSink(beauty);
        tail = tail->AddSink(saturation);
        tail = tail->AddSink(contrast);
        if (exposureValue > 0) {
            auto exposure = ExposureFilter::Create();
            if (!exposure) return fail("GPUPixel exposure filter initialization failed.");
            exposure->SetExposure(exposureValue);
            tail = tail->AddSink(exposure);
        }
        if (blockPixels > 1) {
            auto pixels = PixellationFilter::Create();
            if (!pixels) return fail("GPUPixel pixelation filter initialization failed.");
            pixels->setPixelSize(blockPixels / width);
            tail = tail->AddSink(pixels);
        }
        if (colorLevels < 256) {
            auto posterize = PosterizeFilter::Create();
            if (!posterize) return fail("GPUPixel posterize filter initialization failed.");
            posterize->setColorLevels(std::max(2, colorLevels));
            tail = tail->AddSink(posterize);
        }
        tail->AddSink(output);
        // Both APIs synchronously use GPUPixel's own context queue. No UIView
        // or display link is needed for stills. Readback completes on return.
        source->Render();
        if (output->GetWidth() != width || output->GetHeight() != height)
            return fail("GPUPixel did not produce the expected output dimensions.");
        const uint8_t* pixels = output->GetRgbaBuffer();
        if (!pixels) return fail("GPUPixel returned no RGBA pixels.");
        // SourceImage and NoRotation preserve the supplied byte-row order.
        // Match the official iOS ImageConverter: no additional vertical flip.
        // SinkRawData owns the pointer, so copy before destroying the graph.
        return std::vector<uint8_t>(pixels, pixels + byteCount);
    } catch (const std::exception& exception) {
        return fail(std::string("GPUPixel processing failed: ") + exception.what());
    } catch (...) {
        return fail("GPUPixel processing failed; no substitute image was returned.");
    }
}
} // namespace GPUDemo
