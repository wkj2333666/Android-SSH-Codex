import 'package:flutter/material.dart';

import 'src/t3/ui/t3_app.dart';
import 'src/transport/download_queue.dart';

void main() {
  PublicDownloadStorage.configureFolder(PublicDownloadStorage.defaultT3Folder);
  runApp(const T3App());
}
