import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/screens/music_shell.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';

class _Silent extends Fake implements Playback {
  @override
  Future<void> close() async {}
}

class _DemoController extends MusicController {
  _DemoController()
    : super(
        LibraryStore(Directory.systemTemp),
        _Silent(),
        requireAccount: false,
      );
  @override
  List<Track> get tracks => List.generate(
    12,
    (i) => Track(
      id: 'id$i',
      title: 'Песня $i',
      artist: 'Артист $i',
      source: 'fixture:$i',
      liked: true,
    ),
  );
  @override
  List<Track> get recent => tracks;
  @override
  Iterable<Track> get listeningHistory => [tracks[7], tracks[2]];
  final queries = <String>[];
  @override
  Future<void> searchCatalog(String query, {bool more = false}) async {
    queries.add(query);
  }
}

void main() {
  testWidgets('wave animation stops after leaving home', (tester) async {
    final controller = _DemoController();
    await tester.pumpWidget(
      MaterialApp(home: MusicShell(controller: controller)),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.tap(find.text('Библиотека').last);
    await tester.pumpAndSettle();
    expect(find.text('История'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.close(persist: false);
  });

  for (final size in [
    const Size(320, 640),
    const Size(412, 900),
    const Size(1200, 860),
  ]) {
    testWidgets('home, wave controls and search on $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _DemoController();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: MusicShell(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Моя волна'), findsOneWidget);
      expect(find.text('Недавно слушали'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Настроить'));
      await tester.pumpAndSettle();
      for (final label in [
        'Баланс',
        'Любимое',
        'Открытия',
        'Найти новое',
        'Волна по треку',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final search = find.byTooltip('Поиск');
      expect(tester.getCenter(search).dx, greaterThan(size.width - 70));
      await tester.tap(search);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
      await tester.enterText(find.byType(TextField), 'Песня 2');
      await tester.pump();
      expect(find.text('В библиотеке'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.queries.where((q) => q.isNotEmpty), ['Песня 2']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Моя волна'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Показать все').first);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'История'))
            .selected,
        isTrue,
      );
      expect(find.text('2 трека'), findsOneWidget);
      expect(find.text('Песня 0'), findsNothing);
      await tester.tap(find.text('Все треки'));
      await tester.pumpAndSettle();
      expect(find.text('12 треков'), findsOneWidget);
      await tester.tap(find.text('История'));
      await tester.pumpAndSettle();
      expect(find.text('2 трека'), findsOneWidget);
      await tester.tap(find.text('Скачанные'));
      await tester.pumpAndSettle();
      expect(find.text('Скачанных треков пока нет'), findsOneWidget);
      expect(find.text('Песня 0'), findsNothing);
      await tester.tap(find.text('Аккаунт'));
      await tester.pumpAndSettle();
      expect(find.text('Войти или зарегистрироваться'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.close(persist: false);
    });
  }
}
