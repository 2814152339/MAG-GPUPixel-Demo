# GPUPixel iOS Demo

A minimal, offline iPhone demonstration of the official GPUPixel v1.3.1 image-filter library.

Choose a photo, take a photo, apply, and toggle the original/processed image. Four sliders control face slimming, eye enlargement, smoothing, and whitening. Processing occurs only when applying, not continuously. The deliberately exaggerated preset also uses strong saturation, pixelation and posterization. It is a custom low-quality comparison preset, **not the upstream project's default or recommended image quality**.

No account, server, analytics or photo upload. The bundled starting image is drawn synthetically on the device.

The native application uses the real GPUPixel GPU pipeline. Nonzero face-slimming/eye-enlargement settings invoke the upstream Mars face detector and its bundled models. No fake landmark coordinates are generated. This application does not provide skin-health measurements.

## Build and install

Run `bash scripts/build_ios.sh` on macOS with Xcode 16.4. GitHub Actions uses a standard `macos-15` runner. The script verifies the exact official iOS release SHA-256, compiles an actual arm64 iPhoneOS executable, embeds its dynamic framework and packages an **unsigned IPA**. Sign the IPA locally with Sideloadly and your own Apple ID before installation. Apple credentials are not collected by this project.

## Third-party notices

GPUPixel: https://github.com/pixpark/gpupixel, Apache License 2.0. Its official precompiled framework includes upstream third-party components and resources. This demo does not claim that all bundled third-party binary/model licensing has been independently cleared for commercial redistribution. See `THIRD_PARTY_NOTICES.txt` and the included license text.
