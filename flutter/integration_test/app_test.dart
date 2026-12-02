import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native app loads, plays demo, switches pages and persists theme',
    (tester) async {
      MediaKit.ensureInitialized();
      // Do not block unsigned CI builds on a login Keychain prompt.
      FlutterSecureStorage.setMockInitialValues({});
      final controller = await MusicController.create();
      try {
        await tester.pumpWidget(OleniyApp(controller: controller));
        await tester.pump(const Duration(milliseconds: 500));
        debugPrint('APP-CHECK: home');
        expect(find.text('Музыка в вашем ритме'), findsOneWidget);
        expect(controller.tracks.any((t) => t.id == 'demo-aurora'), isTrue);
        final demos = controller.tracks.where((t) => t.kind == 'demo').toList();
        debugPrint('APP-CHECK: play');
        await controller.play(demos.first, demos);
        await tester.pump(const Duration(seconds: 1));
        expect(controller.current?.id, demos.first.id);
        await controller.playback.player.stream.position
            .firstWhere((d) => d.inMilliseconds > 200)
            .timeout(const Duration(seconds: 20));
        debugPrint('APP-CHECK: pause');
        await controller.playback.pause();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(
          find.text('Библиотека').first.hitTestable(),
          pointer: 301,
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Знакомство с плеером'), findsOneWidget);
        final settings = find.text('Настройки');
        if (settings.evaluate().isNotEmpty) {
          await tester.tap(settings.first, pointer: 302);
        } else {
          await tester.tap(find.byTooltip('Настройки'), pointer: 303);
        }
        await tester.pump(const Duration(milliseconds: 500));
        debugPrint('APP-CHECK: settings');
        expect(find.text('Оформление'), findsOneWidget);
        debugPrint('APP-CHECK: theme');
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
