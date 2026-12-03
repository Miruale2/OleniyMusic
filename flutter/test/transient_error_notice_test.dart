import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/widgets/transient_error_notice.dart';
import 'continuous_wave_test.dart' show StubPlayback;

void main() {
  testWidgets(
    'network notice is on top, cannot intercept controls and expires at two seconds',
    (tester) async {
      final controller = MusicController(
        LibraryStore(Directory('/unused')),
        StubPlayback(),
      );
      var presses = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TransientErrorNotice(
              controller: controller,
              child: Column(
                children: [
                  const Expanded(child: SizedBox.expand()),
                  SizedBox(
                    height: 100,
                    child: TextButton(
                      key: const ValueKey('player-next'),
                      onPressed: () => presses++,
                      child: const Text('Следующий трек'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      controller.report(StateError('Не удалось подключиться к Hitmox'));
      await tester.pump();
      final notice = find.byKey(const ValueKey('transient-error-notice'));
      expect(notice, findsOneWidget);
      expect(
        tester.getBottomLeft(notice).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('player-next'))).dy,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('player-next')));
      expect(presses, 1);
      await tester.pump(const Duration(milliseconds: 1500));
      controller.report(StateError('Не удалось подключиться к Hitmox'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 501));
      expect(notice, findsNothing);
      expect(controller.error, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.close(persist: false);
    },
  );

  testWidgets(
    'new error replaces the old message instead of queuing snackbars',
    (tester) async {
      final controller = MusicController(
        LibraryStore(Directory('/unused')),
        StubPlayback(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: TransientErrorNotice(
            controller: controller,
            child: const SizedBox.expand(),
          ),
        ),
      );
      controller.report(StateError('First failure'));
      await tester.pump();
      controller.report(StateError('Second failure'));
      await tester.pump();
      expect(find.textContaining('First failure'), findsNothing);
      expect(find.textContaining('Second failure'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('Second failure'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.close(persist: false);
    },
  );
}
