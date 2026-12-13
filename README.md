# Face Check

On-device face liveness flow in Flutter: a Face ID-style check in 14 screens.

## Screens

<table>
  <tr><td align="center"><img src="docs/screens/01-intro.png" width="190" alt="Intro"><br><sub>Intro</sub></td><td align="center"><img src="docs/screens/02-camera-access.png" width="190" alt="Camera access"><br><sub>Camera access</sub></td><td align="center"><img src="docs/screens/03-finding-face.png" width="190" alt="Finding face"><br><sub>Finding face</sub></td><td align="center"><img src="docs/screens/04-move-closer.png" width="190" alt="Move closer"><br><sub>Move closer</sub></td></tr>
  <tr><td align="center"><img src="docs/screens/05-too-dark.png" width="190" alt="Too dark"><br><sub>Too dark</sub></td><td align="center"><img src="docs/screens/06-center-face.png" width="190" alt="Center face"><br><sub>Center face</sub></td><td align="center"><img src="docs/screens/07-hold-still.png" width="190" alt="Hold still"><br><sub>Hold still</sub></td><td align="center"><img src="docs/screens/08-scan-1.png" width="190" alt="Scan 1"><br><sub>Scan 1</sub></td></tr>
  <tr><td align="center"><img src="docs/screens/09-scan-1-complete.png" width="190" alt="Scan 1 complete"><br><sub>Scan 1 complete</sub></td><td align="center"><img src="docs/screens/10-scan-2.png" width="190" alt="Scan 2"><br><sub>Scan 2</sub></td><td align="center"><img src="docs/screens/11-depth-check.png" width="190" alt="Depth & attention"><br><sub>Depth & attention</sub></td><td align="center"><img src="docs/screens/12-verified.png" width="190" alt="Verified"><br><sub>Verified</sub></td></tr>
  <tr><td align="center"><img src="docs/screens/13-not-live.png" width="190" alt="Not a live face"><br><sub>Not a live face</sub></td><td align="center"><img src="docs/screens/14-timed-out.png" width="190" alt="Timed out"><br><sub>Timed out</sub></td></tr>
</table>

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

## License
[MIT](LICENSE). Third-party parts (MediaPipe face model data, Inter font, ML Kit,
sample face) keep their own licenses: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
