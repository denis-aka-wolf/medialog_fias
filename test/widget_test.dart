import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/main.dart';
import 'package:medialog_fias/medialog_fias.dart';

class _FakeAppSettingsService extends AppSettingsService {
  @override
  Future<bool> get hasSavedSettings async => false;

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
  });

  testWidgets('открывает экран ручной загрузки ГАР', (tester) async {
    await tester.view.setPhysicalSize(const Size(800, 600));
    await tester.view.setDevicePixelRatio(1);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MedialogFiasApp());

    // На узком окне вкладка ГАР находится за правым краем прокручиваемой панели.
    await tester.ensureVisible(find.text('ГАР'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ГАР'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Управление обновлением ГАР'), findsOneWidget);
    expect(find.text('УСТАНОВЛЕННАЯ ВЕРСИЯ'), findsOneWidget);
    expect(find.text('Проверка ещё не выполнена'), findsOneWidget);
    expect(find.text('Повторить проверку'), findsOneWidget);
    expect(
      find.textContaining(
        'Таблицы ADR/FIAC в SQL Server Medialog пока не изменяются.',
      ),
      findsOneWidget,
    );

    // Проверяем раскрытие настроек расписания, не запуская реальные операции.
    await tester.ensureVisible(find.text('Автоматическое обновление'));
    await tester.tap(find.text('Автоматическое обновление'));
    await tester.pumpAndSettle();
    expect(find.text('Включить ежедневное обновление'), findsOneWidget);
    expect(find.text('Время'), findsOneWidget);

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
    expect(find.text('Автоматически обновлять локальный ГАР'), findsOneWidget);
    expect(find.text('Время запуска'), findsOneWidget);
    expect(find.text('Использовать FIAC_*'), findsOneWidget);
    expect(find.text('Уровень журналирования'), findsOneWidget);
    expect(
      find.text('Удалять ZIP-архив после успешной загрузки'),
      findsOneWidget,
    );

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
