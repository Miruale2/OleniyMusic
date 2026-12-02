import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/app_theme.dart';
import 'package:oleniy_music/main.dart';
import 'package:oleniy_music/models.dart';

void main() {
  const track = Track(
    id: 'test',
    title: 'Северное сияние',
    artist: 'Лесная станция',
    source: 'test.mp3',
  );
  testWidgets('artwork renders offline without a network dependency', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Artwork(track: track, size: 180)),
      ),
    );
    expect(find.byIcon(Icons.music_note), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  for (final design in ['google', 'cyberpunk', 'forest', 'mono']) {
    testWidgets('$design theme supports narrow and desktop screens', (
      tester,
    ) async {
      for (final size in [const Size(320, 640), const Size(1440, 900)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(design, Brightness.light),
            home: Scaffold(
              body: ListView(
                children: [
                  const ListTile(
                    leading: Artwork(track: track),
                    title: Text('Северное сияние'),
                    subtitle: Text('Лесная станция'),
                  ),
                  const TextField(
                    decoration: InputDecoration(labelText: 'Поиск'),
                  ),
                  FilledButton(onPressed: () {}, child: const Text('Слушать')),
                ],
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
      }
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    });
  }
  test('time labels handle seeking and invalid negative positions', () {
    expect(time(const Duration(seconds: 65)), '1:05');
    expect(time(const Duration(seconds: -1)), '0:00');
    expect(time(const Duration(minutes: 65)), '65:00');
  });
}
