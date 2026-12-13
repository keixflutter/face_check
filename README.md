<div align="center">

# Face Check

**On-device face liveness check for Flutter: Face ID-style head scan, 3-D face mesh and anti-spoofing, at display refresh rate.**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Flutter](https://img.shields.io/badge/Flutter-3.50-02569B?logo=flutter)
![Platform](https://img.shields.io/badge/platform-Android%20%7C%20iOS%20(beta)-lightgrey)
![On-device](https://img.shields.io/badge/processing-100%25%20on--device-success)

</div>

---

## Table of contents
- [Overview](#overview)
- [Screens](#screens)
- [Features](#features)
- [How it works](#how-it-works)
- [Performance](#performance)
- [Getting started](#getting-started)
- [Project structure](#project-structure)
- [Configuration](#configuration)
- [Limitations](#limitations)
- [Roadmap](#roadmap)
- [Contributing](#contributing)
- [License](#license)
- [Acknowledgements](#acknowledgements)

## Overview
Face Check asks the user to move their head in a circle twice, like phone face
unlock enrolment, while it tracks the face live. A cyan 3-D face mesh follows the
head, a radial ring of bars fills as each angle is captured, and a final
"depth & attention" step checks that the face is a real, present person, not a
photo or a screen.

Everything runs on the device. No frames or face data leave the phone.

## Screens

<table>
  <tr><td align="center"><img src="docs/screens/01-intro.png" width="190" alt="Intro"><br><sub>Intro</sub></td><td align="center"><img src="docs/screens/02-camera-access.png" width="190" alt="Camera access"><br><sub>Camera access</sub></td><td align="center"><img src="docs/screens/03-finding-face.png" width="190" alt="Finding face"><br><sub>Finding face</sub></td><td align="center"><img src="docs/screens/04-move-closer.png" width="190" alt="Move closer"><br><sub>Move closer</sub></td></tr>
  <tr><td align="center"><img src="docs/screens/05-too-dark.png" width="190" alt="Too dark"><br><sub>Too dark</sub></td><td align="center"><img src="docs/screens/06-center-face.png" width="190" alt="Center face"><br><sub>Center face</sub></td><td align="center"><img src="docs/screens/07-hold-still.png" width="190" alt="Hold still"><br><sub>Hold still</sub></td><td align="center"><img src="docs/screens/08-scan-1.png" width="190" alt="Scan 1"><br><sub>Scan 1</sub></td></tr>
  <tr><td align="center"><img src="docs/screens/09-scan-1-complete.png" width="190" alt="Scan 1 complete"><br><sub>Scan 1 complete</sub></td><td align="center"><img src="docs/screens/10-scan-2.png" width="190" alt="Scan 2"><br><sub>Scan 2</sub></td><td align="center"><img src="docs/screens/11-depth-check.png" width="190" alt="Depth & attention"><br><sub>Depth & attention</sub></td><td align="center"><img src="docs/screens/12-verified.png" width="190" alt="Verified"><br><sub>Verified</sub></td></tr>
  <tr><td align="center"><img src="docs/screens/13-not-live.png" width="190" alt="Not a live face"><br><sub>Not a live face</sub></td><td align="center"><img src="docs/screens/14-timed-out.png" width="190" alt="Timed out"><br><sub>Timed out</sub></td></tr>
</table>

## Features
- **Guided head scan:** two passes around a 48-sector ring. The bars in the
  direction the head points stretch out live, and the next missing angle pulses.
- **Live 3-D face mesh:** a 600-point face surface fitted to the user's eyes and
  face height and rotated by yaw, pitch and roll, lit by its surface normals.
- **Positioning feedback:** no face, move closer, move back, centre your face,
  too dark, hold still.
- **Anti-spoofing checks:**
  - *3-D depth:* planar-parallax test. A photo or screen moves as one flat plane;
    a real nose does not.
  - *Eyes on screen:* frontal pose with both eyes open.
  - *Natural movement:* blink or expression change.
- **Outcomes:** verified, not a live face, timed out, camera access denied.
- **Smooth UI:** ring, mesh and badges are drawn by `CustomPainter` on a `Ticker`,
  so they animate at 60/120 Hz whatever the detector's frame rate. Motion
  prediction hides camera latency.
- **Lightweight:** `flutter/widgets` only (no Material/Cupertino), subset fonts,
  no network calls.

## How it works

```
 Android (Kotlin)                                   Flutter (Dart)
 ─────────────────────────────────────────────      ──────────────────────────────────
 CameraX Preview ───────────────► SurfaceProducer ─► Texture (mirrored, cover-fit)
 CameraX ImageAnalysis 640×480
   KEEP_ONLY_LATEST (drops frames, no backlog)
   └─► ML Kit Face Detection (fast mode,
       landmarks + classification) on the
       camera buffer: InputImage.fromMediaImage
       └─► 21 doubles per face ───── EventChannel ─► FaceCheckController
                                                       ├─ One Euro filters
                                                       ├─ coverage / hints / state machine
                                                       ├─ parallax depth + blink
                                                       └─ velocity → motion prediction
                                                     Ticker (60/120 Hz)
                                                       └─ RingPainter + FaceMeshPainter
```

- **Android** uses a native plugin (`FaceCameraPlugin.kt`): frames never cross
  into Dart, only detection results do.
- **iOS** currently falls back to the `camera` and `google_mlkit_face_detection`
  plugins.
- **Latency compensation:** every result carries the sensor's capture timestamp.
  The UI extrapolates pose and position to the current frame, but only once
  movement clears a noise floor, so the mesh stays steady when the head is still.

## Performance
Measured on a Redmi Note 11 Pro+ (MediaTek Dimensity 920, Android 13), release build:

| Metric | Value |
| --- | --- |
| Detection rate | 17–18 fps (camera + ML Kit) |
| Camera-to-result latency | ~145 ms (≈100 ms camera pipeline + ≈45 ms detection) |
| UI frame rate | display refresh rate (ring, mesh and text are independent of detection) |
| APK size (arm64, release) | ~48 MB |

## Getting started

### Requirements
- Flutter 3.50+ (Dart 3.14+)
- Android: a device with a front camera. CameraX needs API 23+.
- iOS: a physical device (ML Kit does not run on the arm64 simulator), iOS 15.5+.

### Run
```bash
git clone https://github.com/keixflutter/face_check.git
cd face_check
flutter pub get
flutter run --release        # on a connected device
```

### Build an APK
```bash
flutter build apk --release --target-platform android-arm64
```

> **Note:** R8 minification is disabled for release builds because it breaks
> ML Kit's reflection-based component loading.

## Project structure
```
lib/
├── main.dart                     App entry (WidgetsApp, portrait lock)
└── src/
    ├── face_check_page.dart      Screens, layout scaling, ticker
    ├── face_check_controller.dart State machine, filters, checks, timings
    ├── camera_source.dart        Native (Android) / plugin (iOS) camera + detector
    ├── painters.dart             Tick ring, face mesh, badges, icons
    ├── coverage.dart             48-bin head-angle coverage
    ├── liveness_math.dart        One Euro filter, parallax depth, blink detector
    ├── face_mesh_data.dart       Generated 3-D face surface (from MediaPipe)
    └── tokens.dart               Colours and type
android/app/src/main/kotlin/…/
├── FaceCameraPlugin.kt           CameraX + ML Kit pipeline
└── MainActivity.kt               Registers the plugin
assets/                           Inter font subsets, sample face
docs/screens/                     Screenshots used in this README
```

## Configuration
Thresholds live at the top of `lib/src/face_check_controller.dart` and in
`lib/src/liveness_math.dart`:

| Constant | Default | Meaning |
| --- | --- | --- |
| `_yawFull` / `_pitchFull` | 17° / 11° | Head turn and tilt that count as a captured angle |
| `_minSize` / `_maxSize` | 0.40 / 0.86 | Face width relative to the circle |
| `_maxOffCenter` | 0.16 | Allowed distance of the face from the circle centre |
| `_minLuma` | 52 | Mean brightness below which "too dark" is shown |
| `_holdMicros` | 700 ms | Steady frontal time before the scan starts |
| `_completeAt` | 0.94 | Coverage that completes a scan |
| `_scanTimeout` / `_depthTimeout` | 20 s / 8 s | Timeouts per scan / for the final check |
| `ParallaxDepth.threshold` | 0.055 | Nose off-plane residual (in eye-distance units) for "3-D" |

## Limitations
> [!IMPORTANT]
> Face Check is a demonstration of on-device liveness UX and heuristics. It is
> **not** a certified presentation-attack-detection system and should not be the
> only safeguard for payments, identity verification or account recovery.

- The depth check is geometric. It resists printed photos and flat screens, but
  not 3-D masks or replayed videos of the user turning their head.
- Thresholds were tuned on one Android device; other cameras may need tuning.
- iOS uses the slower plugin path and has not been tested on device yet.

## Roadmap
- [ ] Native iOS pipeline (AVFoundation + Vision or ML Kit) matching Android
- [ ] Passive anti-spoofing model (e.g. a quantised MiniFASNet) as an extra signal
- [ ] Packaging as a reusable Flutter plugin with a result callback API
- [ ] Localisation of on-screen copy
- [ ] Automated tests for the coverage, filter and depth logic

## Contributing
Issues and pull requests are welcome.

1. Fork the repository and create a branch: `git checkout -b feat/my-change`
2. Keep `flutter analyze` clean and test on a real device (the camera pipeline
   cannot run on emulators reliably).
3. Use [Conventional Commits](https://www.conventionalcommits.org/) for messages
   (`feat:`, `fix:`, `docs:` …).
4. Open a pull request describing the change and the device(s) you tested on.

## License
Released under the [MIT License](LICENSE).

Third-party material (MediaPipe face model data, Inter font, ML Kit, sample face)
keeps its own license. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Acknowledgements
- [Google ML Kit](https://developers.google.com/ml-kit/vision/face-detection) for face detection
- [MediaPipe](https://github.com/google-ai-edge/mediapipe) for the canonical 3-D face model
- [Inter](https://github.com/rsms/inter) by Rasmus Andersson
- [AndroidX CameraX](https://developer.android.com/media/camera/camerax)
- One Euro filter by Casiez, Roussel & Vogel (CHI 2012)
