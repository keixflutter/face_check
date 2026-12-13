# Third-party notices

The project's own source code is MIT-licensed (see `LICENSE`). It includes or
depends on the following third-party material, which stays under its own license.

## MediaPipe canonical face model — Apache License 2.0
`lib/src/face_mesh_data.dart` is derived from
`mediapipe/modules/face_geometry/data/canonical_face_model.obj` in
[google-ai-edge/mediapipe](https://github.com/google-ai-edge/mediapipe)
(Copyright The MediaPipe Authors). Modifications: the mesh surface was resampled
onto a regular grid, surface normals were computed, the forehead was extended
and the outline trimmed. License: https://www.apache.org/licenses/LICENSE-2.0

## Inter typeface — SIL Open Font License 1.1
`assets/fonts/Inter-*.ttf` are subsets of [Inter](https://github.com/rsms/inter)
by Rasmus Andersson (Copyright The Inter Project Authors). The full license
is in `assets/fonts/OFL.txt`.

## Google ML Kit Face Detection
Downloaded at build time as a binary dependency (`com.google.mlkit:face-detection`,
`google_mlkit_face_detection`) and governed by the
[ML Kit Terms of Service](https://developers.google.com/ml-kit/terms). Not
redistributed in this repository.

## AndroidX CameraX, Flutter and Dart packages
Pulled in at build time under their own licenses (Apache 2.0 / BSD-3-Clause).

## Sample face photo
`assets/images/intro_face.jpg` and the face shown in `docs/screens/` are a
synthetic face generated with StyleGAN2 (Karras et al.); it is not a photo of a
real person. It is an illustration only — replace it with your own artwork if
the generator's terms do not fit your use.
