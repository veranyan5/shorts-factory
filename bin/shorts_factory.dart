import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';

Future<void> main(List<String> arguments) async {
  final exitCode = await Runner().run(arguments);
  exit(exitCode);
}
