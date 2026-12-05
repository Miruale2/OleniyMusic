import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/services/api_client.dart';
import 'package:oleniy_music/widgets/account_dialog.dart';

Future<void> openDialog(
  WidgetTester tester,
  void Function(AccountCredentials?) onResult,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => onResult(
              await showDialog<AccountCredentials>(
                context: context,
                builder: (_) => const AccountDialog(),
              ),
            ),
            child: const Text('Открыть'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Открыть'));
  await tester.pumpAndSettle();
}

Finder field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

void main() {
  testWidgets('login uses the public HTTPS service without a server field', (
    tester,
  ) async {
    AccountCredentials? result;
    await openDialog(tester, (value) => result = value);
    expect(find.text('Вход в Олений Music'), findsOneWidget);
    expect(field('Адрес своего сервера'), findsNothing);
    await tester.enterText(field('Email'), 'admin@example.com');
    await tester.enterText(field('Пароль'), ' password-with-spaces ');
    await tester.tap(find.text('Войти'));
    await tester.pumpAndSettle();
    expect(result!.base, ApiClient.defaultBase);
    expect(result!.email, 'admin@example.com');
    expect(result!.password, ' password-with-spaces ');
    expect(result!.name, isNull);
  });

  testWidgets('registration validates fields and returns the display name', (
    tester,
  ) async {
    AccountCredentials? result;
    await openDialog(tester, (value) => result = value);
    await tester.tap(find.text('Зарегистрироваться'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать'));
    await tester.pumpAndSettle();
    expect(find.text('Введите корректный email'), findsOneWidget);
    expect(find.text('Введите пароль'), findsOneWidget);
    expect(result, isNull);
    await tester.enterText(field('Email'), 'listener@example.com');
    await tester.enterText(field('Пароль'), 'short');
    await tester.enterText(field('Имя'), 'Слушатель');
    await tester.tap(find.text('Создать'));
    await tester.pumpAndSettle();
    expect(find.text('Пароль: 8–128 символов'), findsOneWidget);
    await tester.enterText(field('Пароль'), 'long-password-123');
    await tester.tap(find.text('Создать'));
    await tester.pumpAndSettle();
    expect(result!.name, 'Слушатель');
    expect(result!.base, 'https://music.oleny.fun');
  });

  testWidgets('self-hosting remains opt-in and rejects invalid server URLs', (
    tester,
  ) async {
    AccountCredentials? result;
    await openDialog(tester, (value) => result = value);
    await tester.enterText(field('Email'), 'listener@example.com');
    await tester.enterText(field('Пароль'), 'password-123');
    await tester.tap(find.text('Другой сервер'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Адрес своего сервера'), 'invalid-address');
    await tester.tap(find.text('Войти'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    await tester.enterText(
      field('Адрес своего сервера'),
      'https://self-hosted.example/',
    );
    await tester.tap(find.text('Войти'));
    await tester.pumpAndSettle();
    expect(result!.base, 'https://self-hosted.example');
  });

  testWidgets('cancel returns no credentials', (tester) async {
    AccountCredentials? result;
    var returned = false;
    await openDialog(tester, (value) {
      result = value;
      returned = true;
    });
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(returned, isTrue);
    expect(result, isNull);
  });

  testWidgets('narrow screen and large text keep the form scrollable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openDialog(tester, (_) {});
    await tester.ensureVisible(find.text('Зарегистрироваться'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Зарегистрироваться'));
    await tester.pumpAndSettle();
    expect(find.text('Создать аккаунт'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
