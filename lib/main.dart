import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'src/face_check_page.dart';
import 'src/tokens.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0x00000000),
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
    systemNavigationBarColor: Color(0x00000000),
    systemNavigationBarIconBrightness: Brightness.dark,
  ));
  runApp(const FaceCheckApp());
}

class FaceCheckApp extends StatelessWidget {
  const FaceCheckApp({super.key});

  @override
  Widget build(BuildContext context) => WidgetsApp(
        title: 'Face Check',
        color: FC.blue,
        debugShowCheckedModeBanner: false,
        textStyle: FC.text(15, FontWeight.w400, FC.ink),
        builder: (context, _) => const FaceCheckPage(),
      );
}
