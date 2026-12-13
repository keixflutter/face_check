# Face Check

On-device face liveness flow in Flutter: a Face ID-style check in 14 screens.

## Stack
- **UI:** Flutter 3.50 (`flutter/widgets` only), `CustomPainter` + `Ticker` for the
  radial tick ring, 3-D face mesh and badges at display refresh rate. Inter (subset).
- **Android:** native `FaceCameraPlugin.kt` — CameraX 1.6 Preview → Flutter texture,
  ImageAnalysis (KEEP_ONLY_LATEST) → ML Kit Face Detection 16.1.7 via
  `InputImage.fromMediaImage` (zero copy). Only ~21 doubles per face cross to Dart.
- **iOS:** `camera` + `google_mlkit_face_detection` plugins (not yet tested on device).
- **Liveness (Dart):** One Euro filtering, capture-time motion prediction, 48-bin
  head-angle coverage (2 scans), planar-parallax 3-D check, blink/expression check.
- **Face mesh:** MediaPipe canonical face model (Apache-2.0) resampled to a dot grid
  with normals (`lib/src/face_mesh_data.dart`), fitted to eyes + face height.

## Build
```
flutter build apk --release --target-platform android-arm64
```
R8 minify is off for release: it breaks ML Kit reflection.

## Tuning
Thresholds: top of `lib/src/face_check_controller.dart`,
`ParallaxDepth.threshold` in `lib/src/liveness_math.dart`.
