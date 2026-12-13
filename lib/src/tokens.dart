import 'package:flutter/widgets.dart';

/// Design tokens taken 1:1 from the 390×844 design artboards.
abstract final class FC {
  static const blue = Color(0xFF3E63DD);
  static const green = Color(0xFF2EB872);
  static const red = Color(0xFFE5484D);
  static const ringIdle = Color(0xFFDFE3E6);
  static const muted = Color(0xFFADB5BD);
  static const ink = Color(0xFF11181C);
  static const inkSoft = Color(0xFF687076);
  static const chip = Color(0xFFF1F3F5);
  static const placeholder = Color(0xFFE9ECEF);
  static const badgeBg = Color(0xFFEDF0FF);
  static const scanTint = Color(0x590B1B3A); // #0B1B3A @ 35 %
  static const depthDot = Color(0xFF7DF9FF);
  static const white = Color(0xFFFFFFFF);

  static const font = 'Inter';

  static TextStyle text(double size, FontWeight w, Color c,
          {double height = 1.2, double spacing = 0}) =>
      TextStyle(
        fontFamily: font,
        fontSize: size,
        fontWeight: w,
        color: c,
        height: height,
        letterSpacing: spacing,
        decoration: TextDecoration.none,
      );
}
