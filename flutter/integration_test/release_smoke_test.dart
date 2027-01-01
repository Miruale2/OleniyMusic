import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'native_playback_test.dart' as native;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    testWidgets(
      'Android update channel is registered and rejects external APKs',
      (tester) async {
        const updates = MethodChannel('dev.oleniy.music/updates');
        expect(await updates.invokeMethod<bool>('unmetered'), isA<bool>());
        await expectLater(
          updates.invokeMethod<String>('install', {
            'path': '/sdcard/untrusted-update.apk',
            'build': 999999,
          }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'UPDATE_REJECTED',
            ),
          ),
        );
      },
      timeout: const Timeout(Duration(seconds: 15)),
    );
  }
  native.registerPlaybackTests(smokeOnly: true);
}
