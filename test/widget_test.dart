import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/main.dart';
import 'package:medialog_fias/medialog_fias.dart';

class _FakeAppSettingsService extends AppSettingsService {
  _FakeAppSettingsService({Directory? dataDirectory})
    : _dataDirectory = dataDirectory ?? Directory.systemTemp;

  final Directory _dataDirectory;

  @override
  Future<bool> get hasSavedSettings async => false;

  @override
  Future<Directory> get dataDirectory async => _dataDirectory;

  @override
  Future<AppSettings> load() async => const AppSettings();

  @override
  Future<void> save(AppSettings settings) async {}
}

void main() {
  testWidgets('показывает стартовый экран диагностики', (tester) async {
    await tester.pumpWidget(const MedialogFiasApp());

    expect(find.text('Диагностика адресной базы'), findsOneWidget);
    expect(find.text('Подключить SQL Server'), findsOneWidget);
    expect(find.text('Дубли'), findsOneWidget);
    expect(find.text('Обзор'), findsOneWidget);
    expect(find.text('Отсутствующие связи'), findsOneWidget);
    expect(find.text('Резервные копии'), findsOneWidget);
    expect(find.text('Подготовка ADR'), findsOneWidget);
    expect(find.text('ГАР'), findsOneWidget);
    final mainTabs = tester.widget<TabBar>(find.byType(TabBar).first);
    expect(mainTabs.isScrollable, isFalse);
    expect(mainTabs.tabs, hasLength(6));
  });

  testWidgets('открывает единый центр обновления ГАР', (tester) async {
    late final Directory dataDirectory;
    await tester.runAsync(() async {
      dataDirectory = await Directory.systemTemp.createTemp(
        'medialog_fias_widget_test_',
      );
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        await dataDirectory.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      MedialogFiasApp(
        settingsService: _FakeAppSettingsService(dataDirectory: dataDirectory),
      ),
    );

    await tester.tap(find.text('ГАР'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    for (
      var i = 0;
      i < 100 && find.text('Установленный классификатор').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    Future<void> expectVisibleText(String value) async {
      final finder = find.text(value);
      await tester.scrollUntilVisible(finder, 300);
      expect(finder, findsOneWidget);
    }

    expect(find.text('ГАР · Центр обновления'), findsOneWidget);
    expect(find.text('Установленный классификатор'), findsOneWidget);
    expect(find.text('Проверить обновления'), findsOneWidget);
    expect(find.text('Этапы обновления'), findsOneWidget);
    await expectVisibleText('История выпусков ФНС');
    await expectVisibleText('Автоматическое обновление');
    await expectVisibleText('Локальное хранилище');
    expect(find.text('Локальные данные', skipOffstage: false), findsNothing);
    expect(find.text('Обновления', skipOffstage: false), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('открывает настройки загрузки и FIAC', (tester) async {
    await tester.pumpWidget(
      MedialogFiasApp(settingsService: _FakeAppSettingsService()),
    );

    await tester.tap(find.text('Настройки'));
    await tester.pumpAndSettle();

    expect(find.text('Настройки загрузки и хранения'), findsOneWidget);
    expect(find.text('Каталог данных приложения'), findsOneWidget);
    expect(find.text('Путь к каталогу'), findsOneWidget);
    expect(find.text('Загружать данные в ADR_*'), findsOneWidget);
    expect(find.text('Использовать FIAC_*'), findsOneWidget);
    expect(find.text('Муниципальная'), findsOneWidget);
    await tester.ensureVisible(find.text('Муниципальная'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Муниципальная'));
    await tester.pumpAndSettle();
    expect(find.text('Административная'), findsOneWidget);
    await tester.tap(find.text('Административная'));
    await tester.pumpAndSettle();
    expect(find.text('Административная'), findsOneWidget);
    await tester.ensureVisible(find.text('Загружать квартиры (AS_APARTMENTS)'));
    await tester.pumpAndSettle();
    expect(find.text('Загружать квартиры (AS_APARTMENTS)'), findsOneWidget);

    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('показывает диалог подключения до завершения чтения настроек', (
    tester,
  ) async {
    await tester.pumpWidget(const MedialogFiasApp());
    await tester.tap(find.text('Подключить SQL Server'));
    await tester.pump();

    expect(find.text('Подключение к SQL Server'), findsOneWidget);
    expect(find.text('Сервер'), findsOneWidget);

    await tester.pumpAndSettle();

    expect(find.text('Сервер'), findsOneWidget);
    expect(find.text('Порт'), findsOneWidget);
    expect(find.text('База данных'), findsOneWidget);
    expect(find.text('Способ авторизации'), findsOneWidget);
    expect(find.text('Совместимость со старым SQL Server'), findsOneWidget);
    expect(find.text('Проверить подключение'), findsOneWidget);
    expect(find.text('Сохранить настройки'), findsOneWidget);
    expect(find.text('Подключиться'), findsOneWidget);

    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('закрывает диалог подключения без ошибки контроллера', (
    tester,
  ) async {
    await tester.pumpWidget(const MedialogFiasApp());

    await tester.tap(find.text('Подключить SQL Server'));
    await tester.pumpAndSettle();

    expect(find.text('Подключение к SQL Server'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Подключение к SQL Server'), findsNothing);
    expect(find.text('Подключить SQL Server'), findsOneWidget);
  });
}
