import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/artwork_cache.dart';
import 'package:oleniy_music/widgets/artwork.dart';

void main() {
  testWidgets(
    'cover is decoded from disk, reused and updated when track changes',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('oleniy-art-widget-'),
      ))!;
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC',
      );
      var requests = 0;
      final cache = ArtworkCache(
        directory,
        client: MockClient((request) async {
          requests++;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      Widget app(String id) => ArtworkScope(
        cache: cache,
        child: MaterialApp(
          home: Scaffold(
            body: Artwork(
              track: Track(
                id: id,
                title: 'Song',
                artist: 'Artist',
                source: '',
                artwork: 'https://is1-ssl.mzstatic.com/$id.png',
              ),
              size: 180,
            ),
          ),
        ),
      );
      Future<void> waitForImage() async {
        for (var i = 0; i < 250; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (find.byType(Image).evaluate().isNotEmpty) return;
        }
        fail('Image did not load');
      }

      try {
        await tester.pumpWidget(app('one'));
        await waitForImage();
        expect(requests, 1);
        await tester.pumpWidget(app('one'));
        await tester.pump();
        expect(requests, 1);
        await tester.pumpWidget(app('two'));
        await waitForImage();
        expect(requests, 2);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        cache.dispose();
        await tester.runAsync(() => directory.delete(recursive: true));
      }
    },
  );
}
