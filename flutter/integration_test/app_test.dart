import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/main.dart';
import 'package:oleniy_music/models.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native app requires an account and blocks unauthenticated demo playback',
    (tester) async {
      MediaKit.ensureInitialized();
      // Do not block unsigned CI builds on a login Keychain prompt.
      FlutterSecureStorage.setMockInitialValues({});
      final controller = await MusicController.create();
      try {
        await tester.pumpWidget(OleniyApp(controller: controller));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Войти или зарегистрироваться'), findsOneWidget);
        expect(find.text('Музыка в вашем ритме'), findsNothing);
        expect(controller.signedIn, isFalse);
        expect(
          await controller.play(
            const Track(
              id: 'unauthenticated',
              title: 'Demo',
              artist: 'Fixture',
              source: 'asset:///assets/audio/aurora.mp3',
              kind: 'demo',
            ),
            [],
          ),
          isFalse,
        );
        expect(controller.current, isNull);
        await controller.setDesign('forest');
        await tester.pump(const Duration(milliseconds: 500));
        expect(controller.design, 'forest');
        await controller.setDesign('google');
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        debugPrint('APP-CHECK: close');
        await controller.close();
      }
    },
  );
}
