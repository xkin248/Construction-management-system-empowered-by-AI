import 'package:flutter/widgets.dart';

Future<String?> captureBrowserSelfie(BuildContext context) =>
    Future<String?>.error(UnsupportedError('Browser camera is unavailable'));
