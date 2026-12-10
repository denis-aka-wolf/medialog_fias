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
    expect(find.text('Загрузка ГАР'), findsOneWidget);
  });

  testWidgets('открывает экран ручной загрузки ГАР', (tester) async {
    await tester.pumpWidget(const MedialogFiasApp());

    await tester.tap(find.text('Загрузка ГАР'));
    // Экран сканирует локальное хранилище и показывает indeterminate progress.
    // pumpAndSettle здесь не подходит: анимация индикатора не завершается.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Данные ГАР'), findsOneWidget);
    expect(find.text('Локальные данные'), findsOneWidget);
    expect(find.text('Обновления'), findsOneWidget);
    expect(find.text('Локальное хранилище'), findsOneWidget);

    await tester.tap(find.text('Обновления'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Локальный классификатор'), findsOneWidget);
    expect(find.text('Проверить обновления'), findsOneWidget);
    expect(find.text('Загрузить и установить'), findsOneWidget);
    expect(
      find.textContaining(
        'Таблицы ADR/FIAC в SQL Server Medialog пока не изменяются.',
      ),
      findsOneWidget,
    );

    // Планировщик находится ниже карточки локального классификатора.
    // Прокручиваем список, чтобы лениво построенный заголовок стал доступен.
    await tester.drag(find.byType(ListView).last, const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(find.text('Автоматическое обновление'), findsOneWidget);
    await tester.ensureVisible(find.text('Время запуска'));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString().startsWith('DropdownButton'),
      ),
      findsNWidgets(2),
    );

    await tester.drag(find.byType(ListView).last, const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(find.text('Каталог выпусков ФНС'), findsOneWidget);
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
