import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:nostr_core_enhanced/nostr/schnorr_verifier.dart';

String check(String csv) {
  final rows = csv
      .trim()
      .split('\n')
      .skip(1)
      .map((line) => line.trim().split(','))
      .where((row) => row[4].length == 64)
      .toList();
  bool verify(List<String> row) => SchnorrVerifier.verify(
        pubkey: row[2].toLowerCase(),
        id: row[4].toLowerCase(),
        sig: row[5].toLowerCase(),
      );
  final correct = rows.where((row) => verify(row) == (row[6] == 'TRUE')).length;
  final watch = Stopwatch()..start();
  for (var i = 0; i < 5000; i++) {
    verify(rows[1]);
  }
  final micros = (watch.elapsedMicroseconds / 5000).toStringAsFixed(1);
  final passed =
      SchnorrVerifier.isNative && rows.length == 15 && correct == rows.length;
  return '${passed ? 'PASS' : 'FAIL'} native=${SchnorrVerifier.isNative} '
      'vectors=$correct/${rows.length} microseconds=$micros';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String result;
  try {
    final csv = await rootBundle.loadString('assets/vectors.csv');
    result = 'main ${check(csv)}\nisolate ${await Isolate.run(() => check(csv))}';
  } catch (e) {
    result = 'FAIL $e';
  }
  final path = Platform.environment['NATIVE_CHECK_RESULT'];
  if (path != null) {
    File(path).writeAsStringSync(result);
  }
  debugPrint(result);
  exit(result.contains('FAIL') ? 1 : 0);
}
