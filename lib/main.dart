import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';

import 'src/ui/gar_download_page.dart';
import 'src/ui/region_selection_panel.dart';

enum _GarTabExitChoice { stay, cancel, background }

void main() => runApp(const MedialogFiasApp());

class MedialogFiasApp extends StatelessWidget {
  const MedialogFiasApp({super.key, this.settingsService});

  final AppSettingsService? settingsService;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Medialog ФИАС',
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('ru'), Locale('en')],
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1769AA)),
      useMaterial3: true,
    ),
    home: AddressDiagnosticsPage(settingsService: settingsService),
  );
}

class AddressDiagnosticsPage extends StatefulWidget {
  const AddressDiagnosticsPage({
    super.key,
    this.settingsService,
    this.operationController,
  });

  final AppSettingsService? settingsService;
  final GarDownloadOperationController? operationController;

  @override
  State<AddressDiagnosticsPage> createState() => _AddressDiagnosticsPageState();
}

class _AddressDiagnosticsPageState extends State<AddressDiagnosticsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late final GarDownloadOperationController _garOperationController;
  int _acceptedTabIndex = 0;
  bool _tabExitPromptOpen = false;
  MssqlDatabase? _database;
  MssqlAddressDataDiagnostics? _diagnostics;
  List<AddressTableStorageSummary> _tableInventory = [];
  List<AddressDuplicateRecord> _duplicates = [];
  final Map<String, Future<AddressDuplicateUsageSummary>>
  _duplicateUsageFutures = {};
  final Map<String, Future<AddressDuplicateUsageSummary>>
  _unmatchedUsageFutures = {};
  List<AddressUnmatchedRecord> _unmatched = [];
  bool _duplicatesLoaded = false;
  bool _unmatchedLoaded = false;
  bool _duplicatesLoading = false;
  bool _unmatchedLoading = false;
  bool _inventoryLoading = false;
  bool _backupsLoading = false;
  bool _adrPreflightLoading = false;
  AdrApplyPreflightReport? _adrPreflight;
  String? _adrPreflightError;
  bool _adrMatchLoading = false;
  AdrGarMatchReport? _adrMatchReport;
  String? _adrMatchError;
  GarClassificationProfile? _garClassificationProfile;
  bool _garClassificationLoading = false;
  String? _garClassificationError;
  bool _adrClassificationCrosscheckLoading = false;
  AdrGarClassificationCrosscheckReport? _adrClassificationCrosscheck;
  String? _adrClassificationCrosscheckError;
  List<DatabaseBackupInfo> _databaseBackups = [];
  List<File> _sqlBackups = [];
  String? _backupsError;
  bool _busy = false;
  bool _useFiac = false;
  bool _legacySchema = false;
  String? _error;
  String? _duplicatesError;
  String? _unmatchedError;
  String? _inventoryError;
  String _table = 'Все таблицы';
  String _kind = 'Все идентификаторы';
  String _query = '';
  int _duplicateOffset = 0;
  int _unmatchedOffset = 0;
  late final AppSettingsService _settingsService;
  static const _pageSize = 200;

  bool get _diagnosticsLoading =>
      _inventoryLoading || _duplicatesLoading || _unmatchedLoading;

  @override
  void initState() {
    super.initState();
    _settingsService = widget.settingsService ?? AppSettingsService();
    _garOperationController =
        widget.operationController ?? GarDownloadOperationController();
    _tabs = TabController(length: 6, vsync: this);
    _tabs.addListener(_handleTabChanged);
    _garOperationController.addListener(_handleGarOperationStateChanged);
    Future<void>.microtask(_autoConnect);
  }

  void _handleGarOperationStateChanged() {
    if (mounted) setState(() {});
  }

  void _handleTabChanged() {
    final selectedIndex = _tabs.index;
    if (selectedIndex != _acceptedTabIndex) {
      final previousIndex = _acceptedTabIndex;
      if (previousIndex == 5 &&
          _garOperationController.isActive &&
          !_garOperationController.isBackground) {
        _promptBeforeLeavingGar(selectedIndex);
        return;
      }
      _acceptedTabIndex = selectedIndex;
    }
    if (_tabs.indexIsChanging) return;
    if (_database?.isConnected != true) {
      if (mounted) setState(() {});
      return;
    }
    if (_busy || _diagnosticsLoading) return;
    if (_tabs.index == 1 && !_duplicatesLoaded) {
      _loadDuplicates(reset: true);
    } else if (_tabs.index == 2 && !_unmatchedLoaded) {
      _loadUnmatched(reset: true);
    } else if (_tabs.index == 3) {
      _refreshBackups();
    } else if (_tabs.index == 4) {
      _inspectAdrApplyPreflight();
    }
  }

  void _promptBeforeLeavingGar(int destinationIndex) {
    if (_tabExitPromptOpen) return;
    _tabExitPromptOpen = true;
    _tabs.index = 5;
    unawaited(_resolveGarTabExit(destinationIndex));
  }

  Future<void> _resolveGarTabExit(int destinationIndex) async {
    try {
      final choice = await showDialog<_GarTabExitChoice>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('Операция ГАР выполняется'),
          content: const Text(
            'Можно остаться на вкладке, прервать операцию или продолжить её в фоне.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, _GarTabExitChoice.stay),
              child: const Text('Остаться'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, _GarTabExitChoice.cancel),
              child: const Text('Прервать и перейти'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(context, _GarTabExitChoice.background),
              child: const Text('Продолжить в фоне'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null || choice == _GarTabExitChoice.stay) {
        return;
      }
      if (choice == _GarTabExitChoice.background) {
        _garOperationController.continueInBackground();
      } else {
        _garOperationController.cancel();
        await _garOperationController.completed;
      }
      if (!mounted) return;
      _acceptedTabIndex = destinationIndex;
      _tabs.animateTo(destinationIndex);
    } finally {
      _tabExitPromptOpen = false;
    }
  }

  Future<void> _autoConnect() async {
    try {
      if (!await _settingsService.hasSavedSettings) return;

      final settings = await _settingsService.load();
      final password = settings.sqlIntegratedSecurity
          ? null
          : await _settingsService.loadPassword();
      final windowsPassword =
          settings.sqlIntegratedSecurity &&
              !settings.sqlWindowsUseCurrentAccount
          ? await _settingsService.loadWindowsPassword()
          : null;
      if ((!settings.sqlIntegratedSecurity && password == null) ||
          (settings.sqlIntegratedSecurity &&
              !settings.sqlWindowsUseCurrentAccount &&
              windowsPassword == null)) {
        if (mounted) {
          setState(() {
            _error =
                'Автоподключение невозможно: пароль не сохранён. '
                'Откройте настройки подключения и сохраните пароль.';
          });
        }
        return;
      }

      final authMode = !settings.sqlIntegratedSecurity
          ? 'sqlServer'
          : settings.sqlWindowsUseCurrentAccount
          ? 'windowsCurrent'
          : 'windowsOther';
      await _connect(
        _ConnectionFormResult(
          server: settings.sqlServer,
          port: settings.sqlPort,
          database: settings.sqlDatabase,
          authMode: authMode,
          username: settings.sqlUsername,
          password: password ?? '',
          windowsUsername: settings.sqlWindowsUsername,
          windowsPassword: windowsPassword ?? '',
          rememberPassword: password != null,
          rememberWindowsPassword: windowsPassword != null,
          encrypt: settings.sqlEncrypt,
          trustServerCertificate: settings.sqlTrustServerCertificate,
          allowLegacyTlsLogin: settings.sqlAllowLegacyTlsLogin,
        ),
      );
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = 'Не удалось прочитать настройки подключения: $error',
        );
      }
    }
  }

  @override
  void dispose() {
    _tabs.removeListener(_handleTabChanged);
    _garOperationController.removeListener(_handleGarOperationStateChanged);
    _tabs.dispose();
    final db = _database;
    if (db != null) {
      db.close().whenComplete(MssqlDatabase.shutdownRuntime);
    }
    super.dispose();
  }

  Future<void> _connectDialog() async {
    final result = await showDialog<_ConnectionFormResult>(
      context: context,
      builder: (ctx) => _ConnectionDialog(settingsService: _settingsService),
    );
    if (result != null) await _connect(result);
  }

  Future<void> _openApplicationSettings() async {
    final initial = await _settingsService.load();
    final dataDirectory = await _settingsService.dataDirectory;
    if (!mounted) return;
    final updated = await showDialog<AppSettings>(
      context: context,
      builder: (dialogContext) => _ApplicationSettingsDialog(
        initialSettings: initial.copyWith(dataDirectory: dataDirectory.path),
      ),
    );
    if (updated == null) return;

    final db = _database;
    if (updated.useFiac && db != null) {
      final schema = await MedialogSchemaInspector(db)
          .inspect(includeFiac: true);
      final missingFiacTables = schema.missingTables
          .where(MedialogSchemaInspector.fiacTables.contains)
          .toList();
      final missingFiacColumns = schema.missingColumns.entries
          .where(
            (entry) => MedialogSchemaInspector.fiacTables.contains(entry.key),
          )
          .toList();
      if (missingFiacTables.isNotEmpty || missingFiacColumns.isNotEmpty) {
        final details = <String>[
          ...missingFiacTables.map((table) => 'Таблица: $table'),
          ...missingFiacColumns.map(
            (entry) => '${entry.key}: ${entry.value.join(', ')}',
          ),
        ];
        if (mounted) {
          setState(() {
            _error =
                'Нельзя включить FIAC. Схема неполная:\n'
                '${details.join('\n')}';
          });
        }
        return;
      }
    }

    try {
      await _settingsService.save(updated);
      var saved = await _settingsService.load();
      String? warning;

      final wasScheduleEnabled = initial.schedule['enabled'] == true;
      try {
        final scheduleMessage = await _syncScheduledTask(
          saved,
          wasEnabled: wasScheduleEnabled,
        );
        warning = _appendWarning(warning, scheduleMessage);
      } catch (error) {
        if (saved.schedule['enabled'] == true) {
          saved = saved.copyWith(
            schedule: <String, Object?>{...saved.schedule, 'enabled': false},
          );
          await _settingsService.save(saved);
        }
        warning = _appendWarning(
          warning,
          'Не удалось применить расписание. '
          'Автоматический запуск не считается настроенным: $error',
        );
      }

      if (saved.fiacCleanupPending && db != null) {
        final confirmed = mounted && await _confirmFiacCleanup();
        if (confirmed) {
          try {
            final cleared = await MssqlFiacMaintenanceService(db).clear();
            await _settingsService.markFiacCleanupCompleted();
            saved = await _settingsService.load();
            warning = _appendWarning(
              warning,
              'FIAC очищен: таблиц ${cleared.clearedTableCount}, '
              'удалено строк ${_formatCount(cleared.totalDeleted)}.',
            );
          } catch (error) {
            warning = _appendWarning(
              warning,
              'FIAC отключён и не используется, но очистка не выполнена. '
              'Запрос сохранён: $error',
            );
          }
        } else {
          warning = _appendWarning(
            warning,
            'FIAC отключён и не используется. Очистка отложена до '
            'следующего подтверждения.',
          );
        }
      }

      if (saved.kladrCleanupPending && db != null) {
        final confirmed = mounted && await _confirmKladrCleanup();
        if (confirmed) {
          try {
            final cleared = await MssqlKladrMaintenanceService(db).clear();
            await _settingsService.markKladrCleanupCompleted();
            saved = await _settingsService.load();
            warning = _appendWarning(
              warning,
              cleared.tableExists
                  ? 'KLADR очищен: удалено строк ${_formatCount(cleared.deletedRows)}.'
                  : 'Таблица dbo.KLADR отсутствует, очистка не требовалась.',
            );
          } catch (error) {
            warning = _appendWarning(
              warning,
              'Очистка KLADR не выполнена. Запрос сохранён: $error',
            );
          }
        } else {
          warning = _appendWarning(
            warning,
            'Очистка KLADR отложена до следующего подтверждения.',
          );
        }
      }

      if (db != null) {
        final schema = await MedialogSchemaInspector(db)
            .inspect(includeFiac: saved.isFiacAvailable);
        if (schema.missingTables.isNotEmpty ||
            schema.missingColumns.isNotEmpty) {
          throw StateError(
            'После изменения настроек схема базы не прошла проверку.',
          );
        }
        final service = MssqlAddressDataDiagnostics(
          db,
          useFiac: saved.isFiacAvailable,
        );
        _diagnostics = service;
        _tableInventory = [];
        _duplicates = [];
        _unmatched = [];
        _duplicateUsageFutures.clear();
        _unmatchedUsageFutures.clear();
        _duplicatesLoaded = false;
        _unmatchedLoaded = false;
        _useFiac = saved.isFiacAvailable;
        _legacySchema = schema.profile == MedialogSchemaProfile.legacy;
        _inventoryLoading = true;
        _duplicatesLoading = true;
        _unmatchedLoading = true;
        _tabs.index = 0;
        if (mounted) setState(() {});
        unawaited(_loadInitialDiagnostics(service));
      } else {
        if (mounted) {
          setState(() {
            _useFiac = saved.isFiacAvailable;
          });
        }
      }

      if (mounted) {
        setState(() {
          _error = warning;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось сохранить настройки: $error');
      }
    }
  }

  Future<String?> _syncScheduledTask(
    AppSettings settings, {
    required bool wasEnabled,
  }) async {
    final enabled = settings.schedule['enabled'] == true;
    if (!enabled && !wasEnabled) return null;
    if (!Platform.isWindows) {
      throw UnsupportedError('Планировщик доступен только в Windows.');
    }

    final appDirectory = File(Platform.resolvedExecutable).parent;
    final worker = File(
      '${appDirectory.path}${Platform.pathSeparator}medialog_fias_worker.exe',
    );
    final scheduler = WindowsTaskScheduler(
      commandRunner: const ProcessTaskSchedulerCommandRunner(),
    );

    if (!enabled) {
      await scheduler.unregister(taskName: 'Automatic Update');
      return 'Автоматический запуск worker отключён.';
    }

    if (!await worker.exists()) {
      throw StateError(
        'Фоновый worker не найден рядом с приложением: ${worker.path}. '
        'Запустите приложение из собранного каталога релиза.',
      );
    }

    final hourValue = settings.schedule['hour'];
    final minuteValue = settings.schedule['minute'];
    final hour = hourValue is int ? hourValue : 3;
    final minute = minuteValue is int ? minuteValue : 0;
    await scheduler.register(
      WindowsTaskScheduleConfig(
        executablePath: worker.path,
        workingDirectory: appDirectory.path,
        arguments: const ['--scheduled'],
        hour: hour,
        minute: minute,
      ),
    );
    return 'Автоматический запуск worker настроен ежедневно в '
        '${hour.toString().padLeft(2, '0')}:'
        '${minute.toString().padLeft(2, '0')}.';
  }

  Future<bool> _confirmFiacCleanup() async =>
      await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Очистить отключённый FIAC?'),
          content: const Text(
            'Использование FIAC выключено. Все данные из таблиц FIAC_* '
            'будут удалены. После очистки приложение не будет обращаться '
            'к FIAC, пока этот режим снова не включат. '
            'Автоматическое резервирование FIAC ещё не реализовано. '
            'Перед продолжением убедитесь, что у вас есть резервная копия '
            'базы или эти данные точно больше не нужны.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Пока не очищать'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Очистить FIAC'),
            ),
          ],
        ),
      ) ??
      false;

  Future<bool> _confirmKladrCleanup() async =>
      await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Удалить старый справочник KLADR?'),
          content: const Text(
            'Будут удалены все строки dbo.KLADR. Таблица, её столбцы, индексы '
            'и триггеры останутся на месте. Перед продолжением убедитесь, '
            'что у вас есть резервная копия базы и старый справочник больше '
            'не используется. Если на KLADR ссылаются внешние ключи, '
            'очистка будет отменена.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Пока не удалять'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Удалить KLADR'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _connect(_ConnectionFormResult result) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final db = result.testedDatabase ?? MssqlDatabase(result.sqlSettings);
    try {
      await db.connect();
      await db.testConnection();

      final saveWarning = await _saveConnection(result, _settingsService);
      var appSettings = await _settingsService.load();
      String? fiacWarning;

      if (appSettings.fiacCleanupPending) {
        final confirmed = mounted && await _confirmFiacCleanup();
        if (confirmed) {
          try {
            final clearResult = await MssqlFiacMaintenanceService(db).clear();
            await _settingsService.markFiacCleanupCompleted();
            appSettings = await _settingsService.load();
            fiacWarning =
                'FIAC очищен: таблиц ${clearResult.clearedTableCount}, '
                'удалено строк ${_formatCount(clearResult.totalDeleted)}.';
          } catch (error) {
            fiacWarning =
                'FIAC отключён и не используется, но очистка не выполнена. '
                'Запрос на очистку сохранён и будет предложен снова. $error';
          }
        } else {
          fiacWarning =
              'FIAC отключён и не используется. Очистка данных отложена; '
              'приложение предложит её при следующем подключении.';
        }
      }

      String? kladrWarning;
      if (appSettings.kladrCleanupPending) {
        final confirmed = mounted && await _confirmKladrCleanup();
        if (confirmed) {
          try {
            final clearResult = await MssqlKladrMaintenanceService(db).clear();
            await _settingsService.markKladrCleanupCompleted();
            appSettings = await _settingsService.load();
            kladrWarning = clearResult.tableExists
                ? 'KLADR очищен: удалено строк ${_formatCount(clearResult.deletedRows)}.'
                : 'Таблица dbo.KLADR отсутствует, очистка не требовалась.';
          } catch (error) {
            kladrWarning =
                'Очистка KLADR не выполнена. Запрос сохранён и будет предложен снова. $error';
          }
        } else {
          kladrWarning = 'Очистка KLADR отложена; приложение предложит её при следующем подключении.';
        }
      }

      final schema = await MedialogSchemaInspector(db)
          .inspect(includeFiac: appSettings.isFiacAvailable);
      if (schema.missingTables.isNotEmpty || schema.missingColumns.isNotEmpty) {
        final missing = <String>[
          ...schema.missingTables.map((v) => 'Таблица: $v'),
          ...schema.missingColumns.entries.map(
            (v) => '${v.key}: ${v.value.join(', ')}',
          ),
        ];
        throw StateError('Схема базы не подходит:\n${missing.join('\n')}');
      }
      await SqlSupportSchema(db).install();
      final service = MssqlAddressDataDiagnostics(
        db,
        useFiac: appSettings.isFiacAvailable,
      );
      final old = _database;
      _database = db;
      _diagnostics = service;
      _adrPreflight = null;
      _adrPreflightError = null;
      _adrPreflightLoading = false;
      _adrMatchLoading = false;
      _adrMatchReport = null;
      _adrMatchError = null;
      _garClassificationProfile = null;
      _garClassificationError = null;
      _garClassificationLoading = false;
      _adrClassificationCrosscheckLoading = false;
      _adrClassificationCrosscheck = null;
      _adrClassificationCrosscheckError = null;
      _tableInventory = [];
      _inventoryError = null;
      _inventoryLoading = false;
      _duplicates = [];
      _duplicateUsageFutures.clear();
      _unmatchedUsageFutures.clear();
      _unmatched = [];
      _duplicatesLoaded = false;
      _unmatchedLoaded = false;
      _duplicatesLoading = true;
      _unmatchedLoading = true;
      _duplicatesError = null;
      _unmatchedError = null;
      _inventoryLoading = true;
      _useFiac = appSettings.isFiacAvailable;
      _legacySchema = schema.profile == MedialogSchemaProfile.legacy;
      _tabs.index = 0;
      _duplicateOffset = 0;
      _unmatchedOffset = 0;
      if (old != null) await old.close();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _appendWarning(
            _appendWarning(saveWarning, fiacWarning),
            _appendWarning(
              kladrWarning,
              db.usedLegacyTlsLogin
                  ? 'Подключение установлено в режиме совместимости со старым '
                        'SQL Server. Для входа использован TLS 1.0 и устаревший '
                        'сертификат. При выключенном Encrypt приложение не '
                        'запрашивает TLS для SQL-сеанса; если сервер принудительно '
                        'требует шифрование, действует его настройка.'
                  : null,
            ),
          );
        });
      }
      if (mounted) unawaited(_loadInitialDiagnostics(service));
    } catch (e) {
      final connectionError = db.isConnected
          ? e.toString()
          : await db.describeConnectionFailure(e);
      try {
        await db.close();
      } catch (_) {
        // Preserve the original connection error.
      }
      if (mounted) setState(() => _error = connectionError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshBackups() async {
    final db = _database;
    if (db == null || !db.isConnected || _backupsLoading) return;
    setState(() {
      _backupsLoading = true;
      _backupsError = null;
    });
    try {
      await SqlSupportSchema(db).install();
      final backups = await MssqlBackupService(db).listBackups();
      final dataDirectory = await _settingsService.dataDirectory;
      final directory = Directory(
        '${dataDirectory.path}${Platform.pathSeparator}backups',
      );
      final files = <File>[];
      if (await directory.exists()) {
        await for (final entity in directory.list(followLinks: false)) {
          if (entity is File && entity.path.toLowerCase().endsWith('.sql')) {
            files.add(entity);
          }
        }
        files.sort(
          (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
        );
      }
      if (mounted) {
        setState(() {
          _databaseBackups = backups;
          _sqlBackups = files;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _backupsError = error.toString());
    } finally {
      if (mounted) setState(() => _backupsLoading = false);
    }
  }

  Future<void> _inspectAdrApplyPreflight() async {
    final db = _database;
    if (db == null || !db.isConnected || _adrPreflightLoading) return;
    setState(() {
      _adrPreflightLoading = true;
      _adrPreflightError = null;
      _adrMatchReport = null;
      _adrMatchError = null;
      _adrClassificationCrosscheck = null;
      _adrClassificationCrosscheckError = null;
    });
    try {
      final report = await AdrApplyPreflightService(db).inspect();
      if (mounted && identical(db, _database)) {
        setState(() => _adrPreflight = report);
      }
    } catch (error) {
      if (mounted) setState(() => _adrPreflightError = error.toString());
    } finally {
      if (mounted) setState(() => _adrPreflightLoading = false);
    }
  }

  Future<void> _buildAdrGarMatchPreview() async {
    final db = _database;
    final preflight = _adrPreflight;
    if (db == null ||
        !db.isConnected ||
        preflight == null ||
        _adrMatchLoading) {
      return;
    }
    setState(() {
      _adrMatchLoading = true;
      _adrMatchError = null;
      _adrMatchReport = null;
    });

    GarDatabase? garDatabase;
    try {
      if (preflight.missingTables.isNotEmpty) {
        throw StateError(
          'Сначала устраните отсутствие таблиц ADR: '
          '${preflight.missingTables.join(', ')}.',
        );
      }
      final dataDirectory = await _settingsService.dataDirectory;
      garDatabase = GarDatabase.openInDataDirectory(dataDirectory);
      if (garDatabase.addressObjectCount == 0) {
        throw StateError(
          'Локальный классификатор ГАР пуст. Сначала загрузите и '
          'подготовьте выпуск ГАР на вкладке «Загрузка ГАР».',
        );
      }

      final repository = GarClassifierRepository(garDatabase);
      final report = await MssqlAdrGarMatchService(db).analyze(
        preflight: preflight,
        garObjects: repository.streamAddressObjects(),
        duplicateSourceGuids: repository.findDuplicateActualObjectGuids(),
      );
      if (mounted && identical(db, _database)) {
        setState(() => _adrMatchReport = report);
      }
    } catch (error) {
      if (mounted && identical(db, _database)) {
        setState(() => _adrMatchError = error.toString());
      }
    } finally {
      garDatabase?.close();
      if (mounted && identical(db, _database)) {
        setState(() => _adrMatchLoading = false);
      }
    }
  }

  Future<void> _buildGarClassificationProfile() async {
    if (_garClassificationLoading) return;
    setState(() {
      _garClassificationLoading = true;
      _garClassificationError = null;
      _garClassificationProfile = null;
    });

    GarDatabase? garDatabase;
    try {
      final dataDirectory = await _settingsService.dataDirectory;
      garDatabase = GarDatabase.openInDataDirectory(dataDirectory);
      final report = GarClassificationProfileService(garDatabase).inspect();
      if (mounted) {
        setState(() => _garClassificationProfile = report);
      }
    } catch (error) {
      if (mounted) setState(() => _garClassificationError = error.toString());
    } finally {
      garDatabase?.close();
      if (mounted) setState(() => _garClassificationLoading = false);
    }
  }

  Future<void> _buildAdrClassificationCrosscheck() async {
    final db = _database;
    final preflight = _adrPreflight;
    if (db == null ||
        !db.isConnected ||
        preflight == null ||
        _adrClassificationCrosscheckLoading) {
      return;
    }
    setState(() {
      _adrClassificationCrosscheckLoading = true;
      _adrClassificationCrosscheckError = null;
      _adrClassificationCrosscheck = null;
    });

    GarDatabase? garDatabase;
    try {
      final dataDirectory = await _settingsService.dataDirectory;
      garDatabase = GarDatabase.openInDataDirectory(dataDirectory);
      if (garDatabase.addressObjectCount == 0) {
        throw StateError(
          'Локальный классификатор ГАР пуст. Сначала загрузите выпуск ГАР.',
        );
      }
      final result = await AdrGarClassificationCrosscheckService(
        garDatabase: garDatabase,
        medialogDatabase: db,
      ).inspect(preflight: preflight);
      if (mounted && identical(db, _database)) {
        setState(() => _adrClassificationCrosscheck = result);
      }
    } catch (error) {
      if (mounted && identical(db, _database)) {
        setState(() => _adrClassificationCrosscheckError = error.toString());
      }
    } finally {
      garDatabase?.close();
      if (mounted && identical(db, _database)) {
        setState(() => _adrClassificationCrosscheckLoading = false);
      }
    }
  }

  String _adrMatchStatusLabel(AdrGarMatchStatus status) => switch (status) {
    AdrGarMatchStatus.uniqueGuid => 'Единственный AOGUID',
    AdrGarMatchStatus.ambiguousGuid => 'Неоднозначный AOGUID',
    AdrGarMatchStatus.objectIdCandidate => 'Кандидат по OBJECTID',
    AdrGarMatchStatus.ambiguousObjectId => 'Неоднозначный OBJECTID',
    AdrGarMatchStatus.identityConflict => 'Конфликт идентификаторов',
    AdrGarMatchStatus.unmatched => 'Не найдено',
    AdrGarMatchStatus.duplicateSourceGuid => 'Повтор GUID в ГАР',
  };

  String _adrMatchTargetLabel(AdrGarMatchResult item) {
    final matches = item.guidMatches.isNotEmpty
        ? item.guidMatches
        : item.objectIdMatches;
    if (matches.isEmpty) return '';
    final first = matches.first;
    final more = matches.length > 1 ? ' (+${matches.length - 1})' : '';
    return ' · ${first.tableName} ID ${first.recordId}$more';
  }

  Widget _adrApplyPreflightTab() {
    final theme = Theme.of(context);
    final report = _adrPreflight;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Предварительная проверка перед применением ГАР',
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        const Text(
          'Проверка выполняет только SELECT: читает структуру ADR_*, первичные '
          'ключи, триггеры, внешние ссылки и количество строк. Запись в базу '
          'не выполняется.',
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            onPressed: _adrPreflightLoading || _busy
                ? null
                : _inspectAdrApplyPreflight,
            icon: _adrPreflightLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.fact_check_outlined),
            label: const Text('Проверить структуру ADR_*'),
          ),
        ),
        if (_adrPreflightLoading) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
        ],
        if (_adrPreflightError != null)
          _queryError(_adrPreflightError!, _inspectAdrApplyPreflight),
        if (report != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Профиль классификации локального ГАР',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Агрегирует фактические LEVEL/TYPENAME, показывает исходные '
                    'атрибуты справочников AS_OBJECT_LEVELS и AS_ADDR_OBJ_TYPES '
                    'и проверяет разрешение OBJECTID/PARENTOBJID в обеих '
                    'иерархиях. Читает только локальную SQLite.',
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: _garClassificationLoading || _busy
                        ? null
                        : _buildGarClassificationProfile,
                    icon: _garClassificationLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.account_tree_outlined),
                    label: const Text('Построить профиль ГАР'),
                  ),
                  if (_garClassificationLoading) ...[
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                  ],
                  if (_garClassificationError != null)
                    _queryError(
                      _garClassificationError!,
                      _buildGarClassificationProfile,
                    ),
                  if (_garClassificationProfile case final profile?) ...[
                    const Divider(height: 24),
                    Text(
                      'Выпуск: ${profile.releaseId ?? 'не определён'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _overviewMetric(
                          'Все записи',
                          _formatCount(profile.totalAddressObjects),
                          Icons.dataset_outlined,
                        ),
                        _overviewMetric(
                          'Актуальные',
                          _formatCount(profile.actualAddressObjects),
                          Icons.check_circle_outline,
                        ),
                        _overviewMetric(
                          'Актуальные и активные',
                          _formatCount(profile.activeActualAddressObjects),
                          Icons.verified_outlined,
                        ),
                        _overviewMetric(
                          'Группы дублей OBJECTID',
                          _formatCount(profile.duplicateActualObjectIdGroups),
                          Icons.copy_all,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Распределение LEVEL / TYPENAME',
                      style: theme.textTheme.titleSmall,
                    ),
                    for (final group in profile.groups)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('LEVEL ${group.level} · ${group.typeName}'),
                        subtitle: Text(
                          'Всего ${_formatCount(group.totalCount)} · '
                          'актуальных ${_formatCount(group.actualCount)} · '
                          'активных ${_formatCount(group.activeCount)}'
                          '${group.samples.isEmpty ? '' : '\nПримеры: ${group.samples.join(', ')}'}',
                        ),
                      ),
                    const Divider(height: 24),
                    Text(
                      'Исходные справочники',
                      style: theme.textTheme.titleSmall,
                    ),
                    for (final dictionary in profile.dictionaries)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(dictionary.family),
                        subtitle: Text(
                          'Записей: ${_formatCount(dictionary.recordCount)}',
                        ),
                        children: [
                          if (dictionary.samples.isEmpty)
                            const ListTile(
                              title: Text(
                                'Записи не найдены в текущем выпуске.',
                              ),
                            )
                          else
                            for (final sample in dictionary.samples)
                              ListTile(
                                dense: true,
                                title: Text(
                                  sample.entries
                                      .map(
                                        (entry) =>
                                            '${entry.key} = ${entry.value}',
                                      )
                                      .join(' · '),
                                ),
                              ),
                        ],
                      ),
                    const Divider(height: 24),
                    Text(
                      'Проверка иерархий',
                      style: theme.textTheme.titleSmall,
                    ),
                    for (final hierarchy in profile.hierarchies)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(
                          hierarchy.kind == 'administrative'
                              ? 'Административная AS_ADM.HIERARCHY'
                              : 'Муниципальная AS_MUN.HIERARCHY',
                        ),
                        subtitle: Text(
                          'Всего ${_formatCount(hierarchy.totalCount)} · '
                          'активных ${_formatCount(hierarchy.activeCount)} · '
                          'с родителем ${_formatCount(hierarchy.withParentCount)}\n'
                          'Нет дочернего объекта: ${hierarchy.missingChildCount} · '
                          'только история: ${hierarchy.historicalOnlyChildCount} · '
                          'неоднозначный дочерний объект: ${hierarchy.ambiguousChildCount}\n'
                          'Нет родителя: ${hierarchy.missingParentCount} · '
                          'только история родителя: ${hierarchy.historicalOnlyParentCount} · '
                          'неоднозначный родитель: ${hierarchy.ambiguousParentCount}',
                        ),
                        children: [
                          if (hierarchy.issues.isEmpty)
                            const ListTile(
                              title: Text('Проблемные ссылки не обнаружены.'),
                            )
                          else
                            for (final issue in hierarchy.issues)
                              ListTile(
                                dense: true,
                                leading: const Icon(
                                  Icons.warning_amber_outlined,
                                ),
                                title: Text(
                                  '${issue.side == 'child' ? 'OBJECTID' : 'PARENTOBJID'} = ${issue.objectId}',
                                ),
                                subtitle: Text(
                                  '${issue.message} Ссылок: ${issue.referenceCount}. '
                                  'Активных совпадений: ${issue.resolvedCurrentCount}.',
                                ),
                              ),
                        ],
                      ),
                    const Text(
                      'Результаты являются диагностикой структуры и связей. '
                      'Они не назначают таблицы ADR_* и не разрешают запись.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                  const Divider(height: 24),
                  Text(
                    'Сверка TYPENAME / AS_ADDR_OBJ_TYPES / SOCR',
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Сравнивает TYPENAME с исходными атрибутами словаря типов '
                    'ГАР и фактическими SOCR в ADR-таблицах. Совпадения '
                    'показывают кандидатов, но не назначают целевую таблицу.',
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed:
                        _adrClassificationCrosscheckLoading ||
                            _adrPreflightLoading ||
                            _busy
                        ? null
                        : _buildAdrClassificationCrosscheck,
                    icon: _adrClassificationCrosscheckLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.rule_folder_outlined),
                    label: const Text('Сверить типы со справочником SOCR'),
                  ),
                  if (_adrClassificationCrosscheckLoading) ...[
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(),
                  ],
                  if (_adrClassificationCrosscheckError != null)
                    _queryError(
                      _adrClassificationCrosscheckError!,
                      _buildAdrClassificationCrosscheck,
                    ),
                  if (_adrClassificationCrosscheck case final crosscheck?) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Выпуск ГАР: ${crosscheck.releaseId ?? 'не определён'} · '
                      'строк справочника типов: ${crosscheck.dictionaryRecordCount}',
                      style: theme.textTheme.bodySmall,
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _overviewMetric(
                          'Группы с точным SOCR',
                          _formatCount(crosscheck.groupsWithSocrMatch),
                          Icons.compare_arrows,
                        ),
                        _overviewMetric(
                          'Без строки словаря',
                          _formatCount(crosscheck.groupsWithoutDictionaryMatch),
                          Icons.help_outline,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (final candidate in crosscheck.candidates)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(
                          'LEVEL ${candidate.level} · ${candidate.typeName}',
                        ),
                        subtitle: Text(
                          'Актуальных: ${_formatCount(candidate.actualCount)} · '
                          'активных: ${_formatCount(candidate.activeCount)}\n'
                          'Точное совпадение SOCR: '
                          '${candidate.socrTableMatches.isEmpty ? 'не найдено' : candidate.socrTableMatches.join(', ')}',
                        ),
                        children: [
                          if (candidate.samples.isNotEmpty)
                            ListTile(
                              dense: true,
                              title: const Text('Примеры объектов ГАР'),
                              subtitle: Text(candidate.samples.join(', ')),
                            ),
                          if (candidate.dictionaryCandidates.isEmpty)
                            const ListTile(
                              dense: true,
                              title: Text(
                                'Точное значение TYPENAME в атрибутах '
                                'AS_ADDR_OBJ_TYPES не найдено.',
                              ),
                            )
                          else
                            for (final dictionaryCandidate
                                in candidate.dictionaryCandidates)
                              ListTile(
                                dense: true,
                                title: Text(
                                  'Атрибуты: ${dictionaryCandidate.matchingAttributeNames.join(', ')}',
                                ),
                                subtitle: Text(
                                  'LEVEL справочника: '
                                  '${dictionaryCandidate.levelMatches == null
                                      ? 'не указан'
                                      : dictionaryCandidate.levelMatches!
                                      ? 'совпадает'
                                      : 'не совпадает'}\n'
                                  '${dictionaryCandidate.attributes.entries.map((entry) => '${entry.key}=${entry.value}').join(' · ')}',
                                ),
                              ),
                        ],
                      ),
                    const Divider(height: 20),
                    Text(
                      'Фактические значения SOCR в ADR_*',
                      style: theme.textTheme.titleSmall,
                    ),
                    for (final table in crosscheck.socrTables)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(table.tableName),
                        subtitle: Text(
                          !table.exists
                              ? 'Таблица отсутствует в текущем профиле'
                              : !table.hasSocrColumn
                              ? 'Столбец SOCR отсутствует'
                              : 'Уникальных значений: ${table.values.length}',
                        ),
                        children: [
                          if (table.values.isEmpty)
                            const ListTile(
                              dense: true,
                              title: Text('Непустые значения SOCR не найдены.'),
                            )
                          else
                            for (final value in table.values)
                              ListTile(
                                dense: true,
                                title: Text(value.value),
                                trailing: Text(_formatCount(value.rowCount)),
                              ),
                        ],
                      ),
                    const Text(
                      'Равенство строк без учёта регистра и крайних пробелов '
                      'не подтверждает семантическое соответствие. '
                      'Таблицы-кандидаты требуют проверки по LEVEL, иерархии '
                      'и реальным записям. Запись в SQL Server не выполняется.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'База: ${report.databaseName}',
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    'Профиль: ${report.profile == MedialogSchemaProfile.legacy ? 'старый' : 'текущий'}',
                  ),
                  Text(
                    'Внешних FOREIGN KEY на ADR_*: ${report.externalReferences.length}',
                  ),
                  Text('Активных триггеров: ${report.enabledTriggers.length}'),
                  Text(
                    'PK без подтверждённого KEY_NAME генератора: ${report.unresolvedKeyAllocators.length}',
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Штатный dbo.up_get_id: '
                    '${report.idAllocator.procedureExists ? 'найден' : 'не найден'}',
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(
                    'ID_VALUES: '
                    '${report.idAllocator.valuesTableExists ? 'найдена' : 'не найдена'}'
                    ' · ids_get_method: '
                    '${report.idAllocator.methodFunctionExists ? report.idAllocator.allocatorMethod?.toString() ?? 'ошибка чтения' : 'не найдена'}',
                  ),
                  Text(
                    'Блокировки в определении процедуры: '
                    '${report.idAllocator.usesUpdateLock ? 'UPDLOCK' : 'нет UPDLOCK'}, '
                    '${report.idAllocator.usesRowLock ? 'ROWLOCK' : 'нет ROWLOCK'}',
                  ),
                  Text(
                    'Найденные ключи ID_VALUES для ADR: '
                    '${!report.idAllocator.valuesTableExists
                        ? 'таблица отсутствует'
                        : !report.idAllocator.keyValuesReadable
                        ? 'нет доступа к чтению'
                        : report.idAllocator.keyValues.isEmpty
                        ? 'ключи не найдены'
                        : report.idAllocator.keyValues.entries.map((entry) => '${entry.key} = ${entry.value}').join('; ')}',
                  ),
                  const Text(
                    'Проверка только читает настройки генератора. '
                    'Процедура up_get_id не вызывается, счётчики ID не расходуются. '
                    'Наличие процедуры само по себе не разрешает добавление записей.',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Сопоставление ГАР с текущими ADR_*',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Сверяет актуальные объекты локального ГАР с AOGUID и '
                    'OBJECTID в ADR_*. Читает данные пакетами, не меняет SQL '
                    'Server и не назначает таблицу по LEVEL автоматически.',
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed:
                        _adrMatchLoading ||
                            _adrPreflightLoading ||
                            _busy ||
                            report.missingTables.isNotEmpty
                        ? null
                        : _buildAdrGarMatchPreview,
                    icon: _adrMatchLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.compare_arrows),
                    label: const Text('Сформировать план сопоставления'),
                  ),
                  if (_adrMatchLoading) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                    const SizedBox(height: 6),
                    const Text(
                      'Чтение актуальных объектов ГАР и поиск в ADR_*…',
                    ),
                  ],
                  if (_adrMatchError != null)
                    _queryError(_adrMatchError!, _buildAdrGarMatchPreview),
                  if (_adrMatchReport case final match?) ...[
                    const Divider(height: 24),
                    Text(
                      'Результат: ${_formatCount(match.totalGarObjects)} '
                      'записей ГАР, из них исторических пропущено '
                      '${_formatCount(match.nonActualGarRecords)}',
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _overviewMetric(
                          'Единственный AOGUID',
                          _formatCount(match.uniqueGuidMatches),
                          Icons.link,
                        ),
                        _overviewMetric(
                          'Неоднозначные AOGUID',
                          _formatCount(match.ambiguousGuidMatches),
                          Icons.warning_amber_outlined,
                        ),
                        _overviewMetric(
                          'Кандидаты OBJECTID',
                          _formatCount(match.objectIdCandidates),
                          Icons.help_outline,
                        ),
                        _overviewMetric(
                          'Неоднозначные OBJECTID',
                          _formatCount(match.ambiguousObjectIdMatches),
                          Icons.warning_amber_outlined,
                        ),
                        _overviewMetric(
                          'Конфликты ID',
                          _formatCount(match.identityConflicts),
                          Icons.error_outline,
                        ),
                        _overviewMetric(
                          'Без совпадений',
                          _formatCount(match.unmatched),
                          Icons.link_off,
                        ),
                        _overviewMetric(
                          'Повторы GUID в ГАР',
                          _formatCount(match.duplicateSourceGuidOccurrences),
                          Icons.copy_all,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Совпадение по AOGUID пока подтверждает только внешний '
                      'идентификатор. Оно не означает, что поля можно обновлять: '
                      'правила LEVEL/TYPENAME и связи ещё проверяются.',
                    ),
                    if (match.sourceTableCounts.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Строки-кандидаты по таблицам ADR_*',
                        style: theme.textTheme.titleSmall,
                      ),
                      for (final tableName
                          in match.sourceTableCounts.keys.toList()..sort())
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(tableName),
                          trailing: Text(
                            _formatCount(match.sourceTableCounts[tableName]!),
                          ),
                        ),
                    ],
                    if (match.samples.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Примеры записей (показано до 30 из ${match.samples.length})',
                        style: theme.textTheme.titleSmall,
                      ),
                      for (final item in match.samples.take(30))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            item.status == AdrGarMatchStatus.uniqueGuid
                                ? Icons.link
                                : item.status == AdrGarMatchStatus.unmatched
                                ? Icons.link_off
                                : Icons.warning_amber_outlined,
                          ),
                          title: Text(
                            '${item.name} · ${item.typeName} · LEVEL ${item.level}',
                          ),
                          subtitle: Text(
                            '${_adrMatchStatusLabel(item.status)}'
                            '${_adrMatchTargetLabel(item)}'
                            '\n${item.explanation}',
                          ),
                          isThreeLine: true,
                        ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text('Таблицы', style: theme.textTheme.titleMedium),
          for (final table in report.tables.values)
            Card(
              margin: const EdgeInsets.only(top: 6),
              child: ListTile(
                leading: Icon(
                  report.missingTables.contains(table.name)
                      ? Icons.error_outline
                      : Icons.table_chart_outlined,
                  color: report.missingTables.contains(table.name)
                      ? theme.colorScheme.error
                      : null,
                ),
                title: Text(table.name),
                subtitle: Text(
                  '${_formatCount(table.rowCount)} строк · '
                  'PK: ${table.primaryKeyColumns.isEmpty ? 'не найден' : table.primaryKeyColumns.join(', ')} · '
                  '${table.columns.length} столбцов · '
                  '${table.triggers.length} триггеров\n'
                  'AOGUID NULL: ${_formatCount(table.nullAoguidRows)} · '
                  'групп дублей AOGUID: ${table.duplicateAoguidGroups} · '
                  'групп дублей OBJECTID: ${table.duplicateObjectIdGroups}',
                ),
              ),
            ),
          if (report.externalReferences.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Внешние ссылки на адресные строки',
              style: theme.textTheme.titleMedium,
            ),
            for (final fk in report.externalReferences)
              ListTile(
                dense: true,
                leading: const Icon(Icons.link),
                title: Text('${fk.childTable}.${fk.childColumn}'),
                subtitle: Text(
                  '→ ${fk.parentTable}.${fk.parentColumn} · ${fk.name}',
                ),
              ),
          ],
          const SizedBox(height: 12),
          Text('Ограничения безопасности', style: theme.textTheme.titleMedium),
          for (final note in report.safetyNotes)
            ListTile(
              dense: true,
              leading: const Icon(Icons.info_outline),
              title: Text(note),
            ),
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                'Применение пока заблокировано. Эта проверка не подтверждает '
                'сопоставление ГАР и не разрешает UPDATE, INSERT или DELETE. '
                'Новые внутренние ID и правила классификации ещё требуют '
                'подтверждения.',
                style: TextStyle(color: theme.colorScheme.onErrorContainer),
              ),
            ),
          ),
        ] else if (!_adrPreflightLoading && _adrPreflightError == null)
          const Padding(
            padding: EdgeInsets.only(top: 20),
            child: Text('Проверка ещё не выполнялась.'),
          ),
      ],
    );
  }

  Future<void> _createDatabaseBackup() async {
    final db = _database;
    if (db == null || _busy) return;
    setState(() {
      _busy = true;
      _backupsError = null;
    });
    try {
      await SqlSupportSchema(db).install();
      final receipt = await MssqlBackupService(db)
          .create(DateTime.now().microsecondsSinceEpoch.toString());
      await _refreshBackups();
      if (mounted) {
        final rows = receipt.tableRowCounts.values.fold<int>(
          0,
          (a, b) => a + b,
        );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Копия ${receipt.backupId} проверена: ${receipt.tableRowCounts.length} таблиц, ${_formatCount(rows)} строк.',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _backupsError = 'Не удалось создать копию в БД: $error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createSqlBackup() async {
    final db = _database;
    if (db == null || _busy) return;
    setState(() {
      _busy = true;
      _backupsError = null;
    });
    try {
      final dataDirectory = await _settingsService.dataDirectory;
      final directory = Directory(
        '${dataDirectory.path}${Platform.pathSeparator}backups',
      );
      await directory.create(recursive: true);
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name =
          'medialog_backup_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}_${now.microsecond}.sql';
      final path = '${directory.path}${Platform.pathSeparator}$name';
      final receipt = await MssqlBackupService(db).exportSqlFile(path);
      await _refreshBackups();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'SQL-файл создан: ${receipt.tableCount} таблиц, ${_formatCount(receipt.rowCount)} строк, ${_formatStorageSize(receipt.byteLength)}.',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _backupsError = 'Не удалось создать SQL-файл: $error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _backupsTab() {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Резервное копирование адресного классификатора',
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        const Text(
          'Сохраняются ADR_* и все существующие FIAC_*. Отсутствующие необязательные таблицы пропускаются. FM_ADR не затрагивается.',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            FilledButton.icon(
              onPressed: _busy ? null : _createSqlBackup,
              icon: const Icon(Icons.description_outlined),
              label: const Text('Сделать бэкап в SQL-файл'),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : _createDatabaseBackup,
              icon: const Icon(Icons.storage),
              label: const Text('Сделать бэкап в БД Medialog'),
            ),
            OutlinedButton.icon(
              onPressed: _backupsLoading ? null : _refreshBackups,
              icon: const Icon(Icons.refresh),
              label: const Text('Обновить список'),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text('Копии в базе Medialog', style: theme.textTheme.titleMedium),
        if (_databaseBackups.isEmpty)
          const ListTile(title: Text('Резервных копий в базе пока нет')),
        for (final backup in _databaseBackups)
          ListTile(
            leading: Icon(
              backup.status == 'VERIFIED' ? Icons.verified : Icons.warning,
            ),
            title: Text(backup.backupId),
            subtitle: Text(
              '${backup.createdAt.toLocal()} · ${backup.status} · ${backup.tableCount} таблиц · ${_formatCount(backup.rowCount)} строк',
            ),
          ),
        const Divider(),
        Text('SQL-файлы', style: theme.textTheme.titleMedium),
        if (_sqlBackups.isEmpty)
          const ListTile(title: Text('SQL-файлов пока нет')),
        for (final file in _sqlBackups)
          ListTile(
            leading: const Icon(Icons.description),
            title: Text(file.uri.pathSegments.last),
            subtitle: Text(
              '${file.lastModifiedSync()} · ${_formatStorageSize(file.lengthSync())}',
            ),
            trailing: IconButton(
              tooltip: 'Открыть файл в проводнике',
              icon: const Icon(Icons.folder_open),
              onPressed: Platform.isWindows
                  ? () => Process.start('explorer.exe', ['/select,', file.path])
                  : null,
            ),
          ),
        if (_backupsLoading) const LinearProgressIndicator(),
        if (_backupsError != null)
          Text(
            _backupsError!,
            style: TextStyle(color: theme.colorScheme.error),
          ),
        const SizedBox(height: 8),
        FutureBuilder<Directory>(
          future: _settingsService.dataDirectory,
          builder: (context, snapshot) => Text(
            snapshot.hasData
                ? 'Каталог SQL-файлов: ${snapshot.data!.path}${Platform.pathSeparator}backups'
                : 'Каталог резервных копий загружается…',
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
  }

  Future<void> _loadDuplicates({bool reset = false}) async {
    final service = _diagnostics;
    if (service == null || _busy || _diagnosticsLoading) return;
    if (reset) _duplicateUsageFutures.clear();
    setState(() {
      _duplicatesLoading = true;
      _duplicatesError = null;
    });
    await _fetchDuplicates(service, reset: reset);
  }

  Future<void> _fetchDuplicates(
    MssqlAddressDataDiagnostics service, {
    required bool reset,
  }) async {
    try {
      final offset = reset ? 0 : _duplicateOffset;
      final rows = await service.loadDuplicates(
        offset: offset,
        limit: _pageSize,
      );
      if (mounted && identical(_diagnostics, service)) {
        setState(() {
          _duplicates = reset ? rows : [..._duplicates, ...rows];
          _duplicateOffset = offset + rows.length;
          _duplicatesLoaded = true;
        });
      }
    } catch (error) {
      if (mounted && identical(_diagnostics, service)) {
        setState(() => _duplicatesError = error.toString());
      }
    } finally {
      if (mounted && identical(_diagnostics, service)) {
        setState(() => _duplicatesLoading = false);
      }
    }
  }

  Future<void> _loadUnmatched({bool reset = false}) async {
    final service = _diagnostics;
    if (service == null || _busy || _diagnosticsLoading) return;
    if (reset) _unmatchedUsageFutures.clear();
    setState(() {
      _unmatchedLoading = true;
      _unmatchedError = null;
    });
    await _fetchUnmatched(service, reset: reset);
  }

  Future<void> _fetchUnmatched(
    MssqlAddressDataDiagnostics service, {
    required bool reset,
  }) async {
    try {
      final offset = reset ? 0 : _unmatchedOffset;
      final rows = await service.loadUnmatched(
        offset: offset,
        limit: _pageSize,
      );
      if (mounted && identical(_diagnostics, service)) {
        setState(() {
          _unmatched = reset ? rows : [..._unmatched, ...rows];
          _unmatchedOffset = offset + _pageSize;
          _unmatchedLoaded = true;
        });
      }
    } catch (error) {
      if (mounted && identical(_diagnostics, service)) {
        setState(() => _unmatchedError = error.toString());
      }
    } finally {
      if (mounted && identical(_diagnostics, service)) {
        setState(() => _unmatchedLoading = false);
      }
    }
  }

  Future<void> _loadInitialDiagnostics(
    MssqlAddressDataDiagnostics service,
  ) async {
    await _fetchTableInventory(service);
    if (!mounted || !identical(_diagnostics, service)) return;
    await _fetchDuplicates(service, reset: true);
    if (!mounted || !identical(_diagnostics, service)) return;
    await _fetchUnmatched(service, reset: true);
  }

  Future<void> _reloadTableInventory() async {
    final service = _diagnostics;
    if (service == null || _busy || _diagnosticsLoading) return;
    setState(() {
      _inventoryLoading = true;
      _inventoryError = null;
    });
    await _fetchTableInventory(service);
  }

  Future<void> _fetchTableInventory(MssqlAddressDataDiagnostics service) async {
    try {
      final inventory = await service.loadTableInventory();
      if (mounted && identical(_diagnostics, service)) {
        setState(() {
          _tableInventory = inventory;
          _inventoryError = null;
        });
      }
    } catch (error) {
      if (mounted && identical(_diagnostics, service)) {
        setState(
          () => _inventoryError = 'Не удалось прочитать размеры таблиц: $error',
        );
      }
    } finally {
      if (mounted && identical(_diagnostics, service)) {
        setState(() => _inventoryLoading = false);
      }
    }
  }

  Future<AddressDuplicateUsageSummary> _duplicateUsage(
    AddressDuplicateRecord record,
  ) {
    final key = '${record.tableName}:${record.recordId}';
    return _duplicateUsageFutures.putIfAbsent(
      key,
      () => _diagnostics!.loadDuplicateUsages(
        tableName: record.tableName,
        recordId: record.recordId,
      ),
    );
  }

  Future<AddressDuplicateUsageSummary> _unmatchedUsage(
    AddressUnmatchedRecord record,
  ) {
    final key = '${record.tableName}:${record.recordId}';
    return _unmatchedUsageFutures.putIfAbsent(
      key,
      () => _diagnostics!.loadDuplicateUsages(
        tableName: record.tableName,
        recordId: record.recordId,
      ),
    );
  }

  Future<void> _deleteUnmatchedRecord(AddressUnmatchedRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить несопоставленную запись?'),
        content: Text(
          'Будет удалена запись «${record.name ?? 'Без названия'}» '
          'из таблицы ${record.tableName}, внутренний ID ${record.recordId}. '
          'Перед удалением использования по RM_LINKS и условие отсутствующей '
          '${_useFiac ? 'связи с ФИАС' : 'AOGUID'} будут проверены повторно.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final service = _diagnostics;
    if (service == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await service.deleteUnusedUnmatchedRecord(
        tableName: record.tableName,
        recordId: record.recordId,
      );
      _unmatchedUsageFutures.remove('${record.tableName}:${record.recordId}');
      await _fetchUnmatched(service, reset: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Несопоставленная запись удалена.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить запись: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteDuplicateRecord(AddressDuplicateRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить запись?'),
        content: Text(
          'Будет удалена запись «${record.name ?? 'Без названия'}» '
          'из таблицы ${record.tableName}, внутренний ID ${record.recordId}. '
          'Проверка использований по RM_LINKS будет выполнена повторно.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final service = _diagnostics;
    if (service == null) return;
    final usageKey = '${record.tableName}:${record.recordId}';
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await service.deleteUnusedDuplicateRecord(
        tableName: record.tableName,
        recordId: record.recordId,
        duplicateKind: record.duplicateKind,
        duplicateValue: record.duplicateValue,
      );
      _duplicateUsageFutures.remove(usageKey);
      await _fetchDuplicates(service, reset: true);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Запись удалена.')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить запись: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<AddressDuplicateRecord> get _filteredDuplicates => _duplicates.where((
    r,
  ) {
    final tableOk = _table == 'Все таблицы' || r.tableName == _table;
    final kindOk =
        _kind == 'Все идентификаторы' ||
        (_kind == 'AOGUID' && r.duplicateKind == AddressDuplicateKind.aoguid) ||
        (_kind == 'OBJECTID' &&
            r.duplicateKind == AddressDuplicateKind.objectId);
    final q = _query.toLowerCase();
    final textOk =
        q.isEmpty ||
        (r.name ?? '').toLowerCase().contains(q) ||
        r.duplicateValue.toLowerCase().contains(q) ||
        r.recordId.toString().contains(q);
    return tableOk && kindOk && textOk;
  }).toList();

  List<_DuplicateGroup> get _filteredDuplicateGroups {
    final groups = <String, List<AddressDuplicateRecord>>{};
    for (final record in _filteredDuplicates) {
      final key = [
        record.tableName,
        record.duplicateKind.name,
        record.duplicateValue,
      ].join('\u0000');
      groups.putIfAbsent(key, () => []).add(record);
    }
    return groups.values
        .map((records) => _DuplicateGroup(records.first, records))
        .toList(growable: false);
  }

  List<AddressUnmatchedRecord> get _filteredUnmatched => _unmatched.where((r) {
    final tableOk = _table == 'Все таблицы' || r.tableName == _table;
    final q = _query.toLowerCase();
    final textOk =
        q.isEmpty ||
        (r.name ?? '').toLowerCase().contains(q) ||
        (r.candidateName ?? '').toLowerCase().contains(q) ||
        r.recordId.toString().contains(q);
    return tableOk && textOk;
  }).toList();

  @override
  Widget build(BuildContext context) {
    final connected = _database?.isConnected == true;
    final total = _tableInventory.fold<int>(
      0,
      (sum, table) => sum + (table.exists ? table.rowCount : 0),
    );
    final existingTables = _tableInventory
        .where((table) => table.exists)
        .length;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              'assets/branding/fias-app-icon.png',
              width: 34,
              height: 34,
              filterQuality: FilterQuality.high,
            ),
            const SizedBox(width: 12),
            const Flexible(
              child: Text(
                'Medialog ФИАС',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
            ),
          ],
        ),
        actions: [
          if (connected)
            Chip(
              label: Text(
                _legacySchema
                    ? 'Старая схема Medialog'
                    : 'Новая схема Medialog',
              ),
            ),
          TextButton.icon(
            onPressed: _busy ? null : _connectDialog,
            icon: const Icon(Icons.storage),
            label: Text(connected ? 'Сменить базу' : 'Подключить базу'),
          ),
          TextButton.icon(
            onPressed: _busy ? null : _openApplicationSettings,
            icon: const Icon(Icons.settings_outlined),
            label: const Text('Настройки'),
          ),
          const SizedBox(width: 12),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: [
            Tab(icon: Icon(Icons.dashboard_outlined), text: 'Обзор'),
            const Tab(icon: Icon(Icons.copy_all), text: 'Дубли'),
            const Tab(icon: Icon(Icons.link_off), text: 'Отсутствующие связи'),
            const Tab(
              icon: Icon(Icons.backup_outlined),
              text: 'Резервные копии',
            ),
            const Tab(
              icon: Icon(Icons.fact_check_outlined),
              text: 'Подготовка ADR',
            ),
            Tab(
              icon:
                  _garOperationController.isActive &&
                      _garOperationController.isBackground
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_download_outlined),
              text: 'ГАР',
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            MaterialBanner(
              content: Text(_error!),
              actions: [
                TextButton.icon(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: _error!)),
                  icon: const Icon(Icons.copy),
                  label: const Text('Копировать ошибку'),
                ),
                TextButton(
                  onPressed: () => setState(() => _error = null),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                connected ? _overviewTab(total, existingTables) : _welcome(),
                connected ? _duplicatesTab() : _welcome(),
                connected ? _unmatchedTab() : _welcome(),
                connected ? _backupsTab() : _welcome(),
                connected ? _adrApplyPreflightTab() : _welcome(),
                GarDownloadPage(
                  settingsService: _settingsService,
                  operationController: _garOperationController,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _overviewTab(int totalRows, int existingTables) {
    final inventoryByTable = {
      for (final table in _tableInventory) table.tableName: table,
    };
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _overviewMetric(
              'Строк во всех таблицах',
              _inventoryLoading ? 'Загрузка…' : _formatCount(totalRows),
              Icons.table_rows_outlined,
            ),
            _overviewMetric(
              'Таблиц найдено',
              _inventoryLoading
                  ? 'Загрузка…'
                  : '$existingTables из ${_tableInventory.length}',
              Icons.storage_outlined,
            ),
          ],
        ),
        if (_inventoryLoading) const LinearProgressIndicator(),
        if (_inventoryError != null) ...[
          const SizedBox(height: 12),
          MaterialBanner(
            content: Text(_inventoryError!),
            actions: [
              TextButton(
                onPressed: _inventoryLoading ? null : _reloadTableInventory,
                child: const Text('Повторить'),
              ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        for (final group in addressTableGroups)
          if (_useFiac || group.name != 'Внутренние ФИАС') ...[
            Builder(
              builder: (context) {
                final tables = group.tables
                    .where(
                      (table) => !_legacySchema || table != 'ADR_PLAN_ELEMENT',
                    )
                    .toList(growable: false);
                if (tables.isEmpty) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${group.name} · ${_inventoryLoading ? 'загрузка…' : '${_formatCount(_groupRowCount(group.name))} строк'}',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    if (group.name == 'Внутренние ФИАС')
                      const Text(
                        'Рекомендуется очистить таблицы и хранить данные в ПО Medialog ФИАС.',
                      )
                    else if (group.name == 'Старый справочник')
                      const Text(
                        'Устаревший справочник KLADR. При включённой настройке '
                        'его строки можно удалить после отдельного подтверждения.',
                      )
                    else if (group.name == 'Резервные таблицы')
                      const Text(
                        'Рекомендуется очистить и не использовать. При необходимости '
                        'перезаполните справочники из ПО Medialog ФИАС.',
                      ),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const spacing = 10.0;
                        final columns = ((constraints.maxWidth + spacing) / 220)
                            .floor()
                            .clamp(1, tables.length);
                        return GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: tables.length,
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: columns,
                                crossAxisSpacing: spacing,
                                mainAxisSpacing: spacing,
                                mainAxisExtent: 112,
                              ),
                          itemBuilder: (context, index) {
                            final tableName = tables[index];
                            final storage = inventoryByTable[tableName];
                            return _tableCard(
                              tableName,
                              storage?.rowCount ?? 0,
                              storage,
                            );
                          },
                        );
                      },
                    ),
                    const SizedBox(height: 18),
                  ],
                );
              },
            ),
          ],
      ],
    );
  }

  int _groupRowCount(String groupName) => _tableInventory
      .where((table) => table.groupName == groupName && table.exists)
      .fold<int>(0, (sum, table) => sum + table.rowCount);

  Widget _overviewMetric(String label, String value, IconData icon) => SizedBox(
    width: 245,
    height: 82,
    child: Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 26),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(value, style: Theme.of(context).textTheme.titleLarge),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _tableCard(
    String tableName,
    int rows,
    AddressTableStorageSummary? storage,
  ) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            tableName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (storage == null && _inventoryError != null)
            Text(
              '${_formatCount(rows)} строк · размер недоступен',
              maxLines: 1,
              style: Theme.of(context).textTheme.bodySmall,
            )
          else if (storage == null && _inventoryLoading)
            const Text('Загрузка статистики…', maxLines: 1)
          else if (storage == null || !storage.exists)
            const Text('Таблица не найдена', maxLines: 1)
          else ...[
            Text('${_formatCount(rows)} строк', maxLines: 1),
            Text(
              _formatStorageSize(storage.sizeBytes),
              maxLines: 1,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    ),
  );

  static String? _appendWarning(String? current, String? next) {
    if (next == null || next.isEmpty) return current;
    if (current == null || current.isEmpty) return next;
    return '$current\n$next';
  }

  static String _formatCount(int value) {
    final digits = value.toString();
    final output = StringBuffer();
    for (var index = 0; index < digits.length; index++) {
      if (index > 0 && (digits.length - index) % 3 == 0) output.write(' ');
      output.write(digits[index]);
    }
    return output.toString();
  }

  static String _formatStorageSize(int bytes) {
    const units = ['Б', 'КБ', 'МБ', 'ГБ', 'ТБ'];
    var size = bytes.toDouble();
    var unit = 0;
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit++;
    }
    return unit == 0
        ? '${size.toInt()} ${units[unit]} занято'
        : '${size.toStringAsFixed(1).replaceAll('.', ',')} '
              '${units[unit]} занято';
  }

  Widget _filters(bool duplicates) => Padding(
    padding: const EdgeInsets.all(12),
    child: Wrap(
      spacing: 10,
      runSpacing: 8,
      children: [
        SizedBox(
          width: 220,
          child: DropdownButtonFormField<String>(
            initialValue: _table,
            decoration: const InputDecoration(
              labelText: 'Таблица',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              'Все таблицы',
              ...addressClassifierTables.map((t) => t.name),
            ].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
            onChanged: (v) => setState(() => _table = v ?? 'Все таблицы'),
          ),
        ),
        if (duplicates)
          SizedBox(
            width: 200,
            child: DropdownButtonFormField<String>(
              initialValue: _kind,
              decoration: const InputDecoration(
                labelText: 'Идентификатор',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: const [
                DropdownMenuItem(
                  value: 'Все идентификаторы',
                  child: Text('Все'),
                ),
                DropdownMenuItem(value: 'AOGUID', child: Text('AOGUID')),
                DropdownMenuItem(value: 'OBJECTID', child: Text('OBJECTID')),
              ],
              onChanged: (v) =>
                  setState(() => _kind = v ?? 'Все идентификаторы'),
            ),
          ),
        SizedBox(
          width: 270,
          child: TextField(
            decoration: const InputDecoration(
              labelText: 'Поиск по названию или ID',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        OutlinedButton.icon(
          onPressed: _busy || _diagnosticsLoading
              ? null
              : () => duplicates
                    ? _loadDuplicates(reset: true)
                    : _loadUnmatched(reset: true),
          icon: const Icon(Icons.refresh),
          label: const Text('Обновить'),
        ),
      ],
    ),
  );

  Widget _duplicatesTab() {
    final groups = _filteredDuplicateGroups;
    return Column(
      children: [
        _filters(true),
        if (_duplicatesLoading) const LinearProgressIndicator(),
        if (_duplicatesError != null)
          _queryError(_duplicatesError!, () => _loadDuplicates(reset: true)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Найдено групп: ${groups.length} · '
                  'загружено записей: ${_duplicates.length}',
                ),
                Text(
                  'Использования проверяются по RM_LINKS. Связи, не описанные '
                  'в метаданных Medialog, в этот подсчёт не входят.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: groups.isEmpty
              ? _empty(
                  _duplicatesLoading && !_duplicatesLoaded
                      ? 'Загрузка дублей...'
                      : 'Группы дублей не найдены в загруженной выборке',
                )
              : ListView.builder(
                  itemCount: groups.length,
                  itemBuilder: (ctx, i) {
                    final group = groups[i];
                    final first = group.first;
                    final kind =
                        first.duplicateKind == AddressDuplicateKind.aoguid
                        ? 'AOGUID'
                        : 'OBJECTID';
                    return Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: ExpansionTile(
                        key: ValueKey(
                          '${first.tableName}:$kind:${first.duplicateValue}',
                        ),
                        leading: const Icon(Icons.copy_all),
                        title: Text('${first.tableName} · $kind'),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(
                              first.duplicateValue,
                              style: const TextStyle(fontFamily: 'monospace'),
                            ),
                            Text(
                              '${first.groupSize} записей в группе · '
                              '${group.records.length} загружено',
                            ),
                          ],
                        ),
                        children: [
                          for (final record in group.records)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(
                                      Icons.fiber_manual_record,
                                    ),
                                    title: Text(record.name ?? 'Без названия'),
                                    subtitle: Text(
                                      'ID ${record.recordId} · '
                                      'AOGUID ${record.aoguid ?? '—'} · '
                                      'OBJECTID ${record.objectId ?? '—'}',
                                    ),
                                    trailing: IconButton(
                                      tooltip: 'Копировать ID записи',
                                      icon: const Icon(Icons.content_copy),
                                      onPressed: () => Clipboard.setData(
                                        ClipboardData(
                                          text: record.recordId.toString(),
                                        ),
                                      ),
                                    ),
                                  ),
                                  FutureBuilder<AddressDuplicateUsageSummary>(
                                    future: _duplicateUsage(record),
                                    builder: (context, snapshot) {
                                      if (snapshot.connectionState ==
                                          ConnectionState.waiting) {
                                        return const Padding(
                                          padding: EdgeInsets.only(left: 44),
                                          child: LinearProgressIndicator(),
                                        );
                                      }
                                      if (snapshot.hasError) {
                                        return Padding(
                                          padding: const EdgeInsets.only(
                                            left: 44,
                                          ),
                                          child: Text(
                                            'Не удалось проверить использования: ${snapshot.error}',
                                            style: TextStyle(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .error,
                                            ),
                                          ),
                                        );
                                      }
                                      final usage = snapshot.data!;
                                      if (usage.canDelete) {
                                        return Padding(
                                          padding: const EdgeInsets.only(
                                            left: 44,
                                          ),
                                          child: Row(
                                            children: [
                                              const Expanded(
                                                child: Text(
                                                  'Использований по RM_LINKS не найдено. Запись можно удалить.',
                                                ),
                                              ),
                                              FilledButton.tonalIcon(
                                                onPressed: _busy
                                                    ? null
                                                    : () =>
                                                          _deleteDuplicateRecord(
                                                            record,
                                                          ),
                                                icon: const Icon(
                                                  Icons.delete_outline,
                                                ),
                                                label: const Text('Удалить'),
                                              ),
                                            ],
                                          ),
                                        );
                                      }
                                      return Padding(
                                        padding: const EdgeInsets.only(
                                          left: 44,
                                          bottom: 8,
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Всего использований: ${_formatCount(usage.totalUsageCount)}',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleSmall,
                                            ),
                                            for (final item in usage.usages)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  top: 3,
                                                ),
                                                child: Text(
                                                  '${item.tableName} · RM_TABLES_ID: '
                                                  '${item.rmTablesIds.join(', ')} · '
                                                  '${item.keyField}: '
                                                  '${_formatCount(item.usageCount)}',
                                                ),
                                              ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                  const Divider(height: 16),
                                ],
                              ),
                            ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () => Clipboard.setData(
                                ClipboardData(text: first.duplicateValue),
                              ),
                              icon: const Icon(Icons.copy),
                              label: Text('Копировать $kind'),
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ),
                    );
                  },
                ),
        ),
        _more(_duplicates.length, _duplicatesLoading, () => _loadDuplicates()),
      ],
    );
  }

  Widget _unmatchedTab() {
    final rows = _filteredUnmatched;
    return Column(
      children: [
        _filters(false),
        if (_unmatchedLoading) const LinearProgressIndicator(),
        if (_unmatchedError != null)
          _queryError(_unmatchedError!, () => _loadUnmatched(reset: true)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Использования проверяются по RM_LINKS. Связи, не описанные '
              'в метаданных Medialog, в этот подсчёт не входят. '
              '${_useFiac ? 'Удаление допускается только если запись по-прежнему не сопоставлена с ФИАС.' : 'При отключённом FIAC отображаются записи без AOGUID; удаление повторно проверяет отсутствие AOGUID.'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? _empty(
                  _unmatchedLoading && !_unmatchedLoaded
                      ? 'Загрузка связей...'
                      : 'Несопоставленные записи не найдены в загруженной выборке',
                )
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (ctx, i) {
                    final r = rows[i];
                    return Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    r.name ?? 'Без названия',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                ),
                                Chip(
                                  label: Text(
                                    r.hasCandidate
                                        ? 'Есть кандидат'
                                        : _useFiac
                                        ? 'Совпадений нет'
                                        : 'Нет AOGUID',
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              '${r.tableName} · внутренний ID ${r.recordId}',
                            ),
                            if (r.contextName != null)
                              Text(
                                'Родитель: ${r.contextName} · OBJECTID '
                                '${r.contextObjectId ?? '—'}',
                              ),
                            const Divider(),
                            if (r.hasCandidate) ...[
                              const Text('Возможное соответствие в ФИАС'),
                              Text(
                                '${r.candidateName ?? 'Без названия'} '
                                '${r.candidateShortName ?? ''}',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              Text(
                                'OBJECTID ${r.candidateObjectId ?? '—'} '
                                '· AOGUID ${r.candidateAoguid ?? '—'}',
                              ),
                              Text(
                                'PARENTOBJID ${r.candidateParentObjectId ?? '—'}',
                              ),
                              Text(
                                'Оценка ${r.matchScore ?? '—'} · '
                                '${r.matchReason ?? ''}',
                              ),
                            ] else
                              Text(
                                _useFiac
                                    ? 'Кандидат не найден. Это не означает, что запись нужно удалять или изменять.'
                                    : 'FIAC отключён. Запись включена в список, потому что у неё не заполнен AOGUID. Автоматический подбор не выполняется.',
                              ),
                            const SizedBox(height: 8),
                            FutureBuilder<AddressDuplicateUsageSummary>(
                              future: _unmatchedUsage(r),
                              builder: (context, snapshot) {
                                if (snapshot.connectionState ==
                                    ConnectionState.waiting) {
                                  return const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 6),
                                    child: LinearProgressIndicator(),
                                  );
                                }
                                if (snapshot.hasError) {
                                  return Text(
                                    'Не удалось проверить использования: ${snapshot.error}',
                                    style: TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .error,
                                    ),
                                  );
                                }
                                final usage = snapshot.data!;
                                if (usage.canDelete) {
                                  return Row(
                                    children: [
                                      const Expanded(
                                        child: Text(
                                          'Использований по RM_LINKS не найдено. Запись можно удалить.',
                                        ),
                                      ),
                                      FilledButton.tonalIcon(
                                        onPressed: _busy
                                            ? null
                                            : () => _deleteUnmatchedRecord(r),
                                        icon: const Icon(Icons.delete_outline),
                                        label: const Text('Удалить'),
                                      ),
                                    ],
                                  );
                                }
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Всего использований: ${_formatCount(usage.totalUsageCount)}',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall,
                                    ),
                                    for (final item in usage.usages)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 3),
                                        child: Text(
                                          '${item.tableName} · RM_TABLES_ID: '
                                          '${item.rmTablesIds.join(', ')} · '
                                          '${item.keyField}: '
                                          '${_formatCount(item.usageCount)}',
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        _more(_unmatched.length, _unmatchedLoading, () => _loadUnmatched()),
      ],
    );
  }

  Widget _more(int loaded, bool isLoading, VoidCallback action) => Padding(
    padding: const EdgeInsets.all(10),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('Загружено: $loaded'),
        const SizedBox(width: 12),
        OutlinedButton(
          onPressed: _busy || _diagnosticsLoading ? null : action,
          child: Text(isLoading ? 'Загрузка...' : 'Загрузить ещё'),
        ),
      ],
    ),
  );

  Widget _empty(String text) => Center(child: Text(text));

  Widget _queryError(String error, VoidCallback retry) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    child: Row(
      children: [
        const Icon(Icons.error_outline, color: Colors.red),
        const SizedBox(width: 8),
        Expanded(child: SelectableText(error)),
        TextButton(
          onPressed: _diagnosticsLoading ? null : retry,
          child: const Text('Повторить'),
        ),
      ],
    ),
  );

  Widget _welcome() => Center(
    child: SizedBox(
      width: 540,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              'assets/branding/fias-app-icon.png',
              width: 112,
              height: 112,
              filterQuality: FilterQuality.high,
            ),
            const SizedBox(height: 16),
            Text(
              'Диагностика адресной базы',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            const Text(
              'Подключись к базе Medialog, чтобы проверить повторы '
              'идентификаторов и найти записи без точной связи с ФИАС. '
              'Диагностика работает только на чтение и не исправляет данные.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _busy ? null : _connectDialog,
              icon: const Icon(Icons.storage),
              label: const Text('Подключить SQL Server'),
            ),
          ],
        ),
      ),
    ),
  );
}

class _DuplicateGroup {
  const _DuplicateGroup(this.first, this.records);

  final AddressDuplicateRecord first;
  final List<AddressDuplicateRecord> records;
}

class _ConnectionFormResult {
  const _ConnectionFormResult({
    required this.server,
    required this.port,
    required this.database,
    required this.authMode,
    required this.username,
    required this.password,
    required this.windowsUsername,
    required this.windowsPassword,
    required this.rememberPassword,
    required this.rememberWindowsPassword,
    required this.encrypt,
    required this.trustServerCertificate,
    required this.allowLegacyTlsLogin,
    this.testedDatabase,
  });

  final String server, port, database, authMode;
  final String username, password, windowsUsername, windowsPassword;
  final bool rememberPassword, rememberWindowsPassword;
  final bool encrypt, trustServerCertificate;
  final bool allowLegacyTlsLogin;
  final MssqlDatabase? testedDatabase;

  SqlServerSettings get sqlSettings => SqlServerSettings(
    host: server,
    port: port.isEmpty ? 1433 : int.parse(port),
    database: database,
    integratedSecurity: authMode != 'sqlServer',
    username: username,
    password: password,
    useCurrentWindowsAccount: authMode == 'windowsCurrent',
    windowsUsername: windowsUsername,
    windowsPassword: windowsPassword,
    encrypt: encrypt,
    trustServerCertificate: trustServerCertificate,
    allowLegacyTlsLogin: allowLegacyTlsLogin,
  );
}

Future<String?> _saveConnection(
  _ConnectionFormResult result,
  AppSettingsService settingsService,
) async {
  try {
    final sqlAuthentication = result.authMode == 'sqlServer';
    final current = await settingsService.load();
    await settingsService.save(
      current.copyWith(
        sqlServer: result.server,
        sqlPort: result.port,
        sqlDatabase: result.database,
        sqlIntegratedSecurity: !sqlAuthentication,
        sqlUsername: sqlAuthentication ? result.username : '',
        sqlWindowsUseCurrentAccount: result.authMode == 'windowsCurrent',
        sqlWindowsUsername: result.authMode == 'windowsOther'
            ? result.windowsUsername
            : '',
        sqlEncrypt: result.encrypt,
        sqlTrustServerCertificate: result.trustServerCertificate,
        sqlAllowLegacyTlsLogin: result.allowLegacyTlsLogin,
      ),
    );
    if (sqlAuthentication && result.rememberPassword) {
      await settingsService.savePassword(result.password);
    } else {
      await settingsService.clearPassword();
    }
    if (result.authMode == 'windowsOther' && result.rememberWindowsPassword) {
      await settingsService.saveWindowsPassword(result.windowsPassword);
    } else {
      await settingsService.clearWindowsPassword();
    }
    return null;
  } catch (error) {
    return 'Не удалось сохранить настройки подключения: $error';
  }
}

/// Диалог владеет контроллерами и освобождает их после закрывающей анимации.
class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog({required this.settingsService});

  final AppSettingsService settingsService;

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  late final TextEditingController _server,
      _port,
      _database,
      _username,
      _password,
      _windowsUsername,
      _windowsPassword;
  String _authMode = 'windowsCurrent';
  bool _encrypt = false;
  bool _trustServerCertificate = true;
  bool _allowLegacyTlsLogin = false;
  bool _rememberPassword = false;
  bool _rememberWindowsPassword = false;
  bool _testing = false, _testSucceeded = false;
  bool _userEdited = false;
  String? _testMessage;

  @override
  void initState() {
    super.initState();
    _server = TextEditingController(text: 'localhost');
    _port = TextEditingController();
    _database = TextEditingController(text: 'Medialog');
    _username = TextEditingController();
    _password = TextEditingController();
    _windowsUsername = TextEditingController();
    _windowsPassword = TextEditingController();
    Future<void>.microtask(_restoreConnection);
  }

  Future<void> _restoreConnection() async {
    try {
      final saved = await widget.settingsService.load();
      String? savedPassword;
      String? savedWindowsPassword;
      if (!saved.sqlIntegratedSecurity) {
        savedPassword = await widget.settingsService.loadPassword();
      } else if (!saved.sqlWindowsUseCurrentAccount) {
        savedWindowsPassword = await widget.settingsService
            .loadWindowsPassword();
      }
      if (!mounted || _userEdited) return;
      setState(() {
        _server.text = saved.sqlServer;
        _port.text = saved.sqlPort;
        _database.text = saved.sqlDatabase;
        _username.text = saved.sqlUsername;
        _password.text = savedPassword ?? '';
        _windowsUsername.text = saved.sqlWindowsUsername;
        _windowsPassword.text = savedWindowsPassword ?? '';
        _authMode = !saved.sqlIntegratedSecurity
            ? 'sqlServer'
            : saved.sqlWindowsUseCurrentAccount
            ? 'windowsCurrent'
            : 'windowsOther';
        _rememberPassword = savedPassword != null;
        _rememberWindowsPassword = savedWindowsPassword != null;
        _encrypt = saved.sqlEncrypt;
        _trustServerCertificate = saved.sqlTrustServerCertificate;
        _allowLegacyTlsLogin = saved.sqlAllowLegacyTlsLogin;
      });
    } catch (error) {
      if (!mounted || _userEdited) return;
      setState(() {
        _testSucceeded = false;
        _testMessage = 'Не удалось восстановить сохранённые настройки: $error';
      });
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _port.dispose();
    _database.dispose();
    _username.dispose();
    _password.dispose();
    _windowsUsername.dispose();
    _windowsPassword.dispose();
    super.dispose();
  }

  _ConnectionFormResult _result({MssqlDatabase? testedDatabase}) =>
      _ConnectionFormResult(
        server: _server.text.trim(),
        port: _port.text.trim(),
        database: _database.text.trim(),
        authMode: _authMode,
        username: _username.text.trim(),
        password: _password.text,
        windowsUsername: _windowsUsername.text.trim(),
        windowsPassword: _windowsPassword.text,
        rememberPassword: _rememberPassword,
        rememberWindowsPassword: _rememberWindowsPassword,
        encrypt: _encrypt,
        trustServerCertificate: _trustServerCertificate,
        allowLegacyTlsLogin: _allowLegacyTlsLogin,
        testedDatabase: testedDatabase,
      );

  String? _validate() {
    if (_server.text.trim().isEmpty) return 'Укажи сервер SQL Server.';
    if (_database.text.trim().isEmpty) return 'Укажи имя базы данных.';
    if (_allowLegacyTlsLogin && _encrypt) {
      return 'Режим совместимости старого TLS login работает только при '
          'выключенном шифровании сеанса.';
    }
    if (_allowLegacyTlsLogin && _authMode == 'windowsOther') {
      return 'Режим совместимости старого TLS login поддерживает только '
          'SQL Server или текущую учётную запись Windows.';
    }
    if (_port.text.trim().isNotEmpty) {
      final value = int.tryParse(_port.text.trim());
      if (value == null || value < 1 || value > 65535) {
        return 'Порт должен быть числом от 1 до 65535.';
      }
    }
    if (_authMode == 'sqlServer') {
      if (_username.text.trim().isEmpty) return 'Укажи логин SQL Server.';
      if (_password.text.isEmpty) return 'Укажи пароль SQL Server.';
    }
    if (_authMode == 'windowsOther') {
      if (_windowsUsername.text.trim().isEmpty) {
        return 'Укажи учётную запись Windows, например DOMAIN\\username.';
      }
      if (_windowsPassword.text.isEmpty) return 'Укажи пароль Windows.';
    }
    final server = _server.text.trim();
    if (server.contains(r'\')) {
      if (_port.text.trim().isEmpty) {
        return r'Для именованного экземпляра укажи TCP-порт и имя компьютера, например MEDIALOG\MSSQL и 1433.';
      }
      if (!RegExp(r'^[^\\]+\\[^\\]+$').hasMatch(server)) {
        return r'Укажи сервер и экземпляр в формате MEDIALOG\MSSQL.';
      }
    }
    return null;
  }

  Future<void> _connectAndClose() async {
    final validation = _validate();
    if (validation != null) {
      setState(() {
        _testMessage = validation;
        _testSucceeded = false;
      });
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
      _testSucceeded = false;
    });
    final db = MssqlDatabase(_result().sqlSettings);
    var handedOff = false;
    try {
      await db.connect();
      await db.testConnection();
      if (!mounted) return;
      handedOff = true;
      Navigator.pop(context, _result(testedDatabase: db));
    } catch (error) {
      final details = await db.describeConnectionFailure(error);
      if (mounted) {
        setState(() {
          _testSucceeded = false;
          _testMessage = details;
        });
      }
    } finally {
      if (!handedOff) {
        try {
          await db.close();
        } catch (_) {
          // Preserve the original connection error.
        }
      }
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _testConnection() async {
    final validation = _validate();
    if (validation != null) {
      setState(() {
        _testMessage = validation;
        _testSucceeded = false;
      });
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    final db = MssqlDatabase(_result().sqlSettings);
    try {
      await db.connect();
      await db.testConnection();
      if (mounted) {
        setState(() {
          _testSucceeded = true;
          _testMessage = db.usedLegacyTlsLogin
              ? 'Подключение успешно в режиме совместимости со старым SQL Server. '
                    'Использован устаревший TLS 1.0 login handshake.'
              : 'Подключение успешно. SQL Server ответил на запрос, база доступна.';
        });
      }
    } catch (error) {
      final details = await db.describeConnectionFailure(error);
      if (mounted) {
        setState(() {
          _testSucceeded = false;
          _testMessage = details;
        });
      }
    } finally {
      try {
        await db.close();
      } catch (_) {
        // Preserve the connection test result.
      }
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _saveSettings() async {
    final validation = _validate();
    if (validation != null) {
      setState(() {
        _testMessage = validation;
        _testSucceeded = false;
      });
      return;
    }

    setState(() {
      _testing = true;
      _testMessage = null;
      _testSucceeded = false;
    });
    try {
      final warning = await _saveConnection(_result(), widget.settingsService);
      if (mounted) {
        setState(() {
          _testSucceeded = warning == null;
          _testMessage = warning ?? 'Настройки подключения сохранены.';
        });
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String hint,
    String helper, {
    bool obscure = false,
    TextInputType? keyboardType,
  }) => TextField(
    controller: controller,
    obscureText: obscure,
    keyboardType: keyboardType,
    maxLines: 1,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helper,
      border: const OutlineInputBorder(),
    ),
    onChanged: (_) {
      _userEdited = true;
      if (_testMessage != null) {
        setState(() {
          _testMessage = null;
          _testSucceeded = false;
        });
      }
    },
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Подключение к SQL Server'),
    content: SizedBox(
      width: 620,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: _field(
                    _server,
                    'Сервер',
                    'localhost',
                    r'Имя компьютера/IP; экземпляр можно указать с TCP-портом.',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _field(
                    _port,
                    'Порт',
                    '1433',
                    'TCP-порт SQL Server.',
                    keyboardType: TextInputType.number,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _field(_database, 'База данных', 'Medialog', 'Имя базы данных.'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _authMode,
              decoration: const InputDecoration(
                labelText: 'Способ авторизации',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                  value: 'windowsCurrent',
                  child: Text('Windows: текущая учётная запись'),
                ),
                DropdownMenuItem(
                  value: 'windowsOther',
                  child: Text('Windows: другая учётная запись'),
                ),
                DropdownMenuItem(
                  value: 'sqlServer',
                  child: Text('SQL Server: логин и пароль'),
                ),
              ],
              onChanged: (value) => setState(() {
                _userEdited = true;
                _authMode = value ?? 'windowsCurrent';
                _testMessage = null;
              }),
            ),
            const SizedBox(height: 8),
            if (_authMode == 'windowsCurrent')
              const Text(
                'Подключение выполняется от имени пользователя Windows, запустившего приложение.',
              )
            else if (_authMode == 'windowsOther') ...[
              _field(
                _windowsUsername,
                'Учётная запись Windows',
                r'DOMAIN\username',
                'Доменная или локальная учётная запись Windows.',
              ),
              const SizedBox(height: 8),
              _field(
                _windowsPassword,
                'Пароль Windows',
                'Введите пароль',
                'Пароль используется только для входа.',
                obscure: true,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _rememberWindowsPassword,
                onChanged: (value) => setState(() {
                  _userEdited = true;
                  _rememberWindowsPassword = value ?? false;
                }),
                title: const Text(
                  'Сохранить пароль Windows на этом компьютере',
                ),
                subtitle: const Text(
                  'Пароль будет защищён Windows DPAPI и доступен только текущей учётной записи Windows.',
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ] else ...[
              _field(
                _username,
                'Логин SQL Server',
                'например, sa или medialog_user',
                'Пользователь SQL Server.',
              ),
              const SizedBox(height: 8),
              _field(
                _password,
                'Пароль SQL Server',
                'Введите пароль',
                'Пароль пользователя SQL Server.',
                obscure: true,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _rememberPassword,
                onChanged: (value) => setState(() {
                  _userEdited = true;
                  _rememberPassword = value ?? false;
                }),
                title: const Text('Сохранить пароль на этом компьютере'),
                subtitle: const Text(
                  'Пароль будет защищён средствами Windows DPAPI.',
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _allowLegacyTlsLogin,
              onChanged: (value) => setState(() {
                _userEdited = true;
                _allowLegacyTlsLogin = value ?? false;
                _testMessage = null;
                _testSucceeded = false;
              }),
              title: const Text('Совместимость со старым SQL Server'),
              subtitle: const Text(
                'Разрешает TLS 1.0 только для входа, если обычный TLS handshake '
                'сброшен сервером. Поддерживается для SQL Server и текущей '
                'учётной записи Windows; не работает при включённом '
                '«Шифровать соединение».',
              ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            const SizedBox(height: 16),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Параметры шифрования',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _encrypt,
              onChanged: (value) => setState(() {
                _userEdited = true;
                _encrypt = value ?? false;
                _testMessage = null;
                _testSucceeded = false;
              }),
              title: const Text('Шифровать соединение'),
              subtitle: const Text(
                'Encrypt. Включает шифрование соединения с SQL Server.',
              ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _trustServerCertificate,
              onChanged: (value) => setState(() {
                _userEdited = true;
                _trustServerCertificate = value ?? false;
                _testMessage = null;
                _testSucceeded = false;
              }),
              title: const Text('Доверять сертификату сервера'),
              subtitle: const Text(
                'TrustServerCertificate. Пропускает проверку сертификата сервера. '
                'Включай только для доверенного SQL Server.',
              ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            const SizedBox(height: 8),
            const Text(
              'Драйвер и строка подключения выбираются автоматически. Дополнительные параметры доступны выше.',
              style: TextStyle(fontSize: 12),
            ),
            if (_testMessage != null) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SelectableText(
                      _testMessage!,
                      style: TextStyle(
                        color: _testSucceeded
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Копировать сообщение',
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: _testMessage!)),
                    icon: const Icon(Icons.copy),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _testing ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      OutlinedButton.icon(
        onPressed: _testing ? null : _testConnection,
        icon: _testing
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.wifi_tethering),
        label: const Text('Проверить подключение'),
      ),
      TextButton(
        onPressed: _testing ? null : _saveSettings,
        child: const Text('Сохранить настройки'),
      ),
      FilledButton(
        onPressed: _testing ? null : _connectAndClose,
        child: const Text('Подключиться'),
      ),
    ],
  );
}

class _ApplicationSettingsDialog extends StatefulWidget {
  const _ApplicationSettingsDialog({required this.initialSettings});

  final AppSettings initialSettings;

  @override
  State<_ApplicationSettingsDialog> createState() =>
      _ApplicationSettingsDialogState();
}

class _ApplicationSettingsDialogState
    extends State<_ApplicationSettingsDialog> {
  late bool _scheduleEnabled;
  late TimeOfDay _scheduleTime;
  late bool _loadAdr;
  late bool _useFiac;
  late bool _removeKladr;
  late bool _loadApartments;
  late bool _verifyArchiveSha256;
  late bool _deleteUnusedArchiveFilesAfterSha;
  late bool _downloadAllRegions;
  late Set<String> _selectedRegionCodes;
  late GarArchiveProcessingMode _archiveProcessingMode;
  late String _hierarchyKind;
  late String _backupMode;
  late String _loggingLevel;
  late final TextEditingController _dataDirectoryController;
  bool? _scheduleRegistered;
  bool _scheduleStatusLoading = Platform.isWindows;

  @override
  void initState() {
    super.initState();
    if (_scheduleStatusLoading) unawaited(_loadScheduleRegistered());
    final settings = widget.initialSettings;
    final schedule = settings.schedule;
    _scheduleEnabled = schedule['enabled'] == true;
    final scheduleHour = schedule['hour'];
    final scheduleMinute = schedule['minute'];
    _scheduleTime = TimeOfDay(
      hour: scheduleHour is int && scheduleHour >= 0 && scheduleHour <= 23
          ? scheduleHour
          : 3,
      minute:
          scheduleMinute is int && scheduleMinute >= 0 && scheduleMinute <= 59
          ? scheduleMinute
          : 0,
    );
    _loadAdr = settings.loadAdr;
    _useFiac = settings.useFiac;
    _removeKladr = settings.removeKladr;
    _loadApartments = settings.loadApartments;
    _verifyArchiveSha256 = settings.verifyArchiveSha256;
    _deleteUnusedArchiveFilesAfterSha =
        settings.deleteUnusedArchiveFilesAfterSha;
    _downloadAllRegions = settings.downloadAllRegions;
    _selectedRegionCodes = settings.selectedRegionCodes.toSet();
    _archiveProcessingMode = settings.archiveProcessingMode;
    _hierarchyKind = settings.hierarchyKind;
    _backupMode = settings.backupMode;
    _loggingLevel = settings.loggingLevel;
    _dataDirectoryController = TextEditingController(
      text: settings.dataDirectory,
    );
  }

  Future<void> _loadScheduleRegistered() async {
    bool? registered;
    try {
      registered = await WindowsTaskScheduler(
        commandRunner: const ProcessTaskSchedulerCommandRunner(),
      ).isRegistered(taskName: 'Automatic Update');
    } catch (_) {
      registered = null;
    }
    if (!mounted) return;
    setState(() {
      _scheduleRegistered = registered;
      _scheduleStatusLoading = false;
    });
  }

  @override
  void dispose() {
    _dataDirectoryController.dispose();
    super.dispose();
  }

  Future<void> _chooseScheduleTime() async {
    final selected = await showTimePicker(
      context: context,
      initialTime: _scheduleTime,
      helpText: 'Время ежедневной проверки',
    );
    if (selected != null && mounted) {
      setState(() => _scheduleTime = selected);
    }
  }

  Future<void> _chooseDataDirectory() async {
    if (!Platform.isWindows) return;
    final selected = _dataDirectoryController.text.trim().replaceAll("'", "''");
    final script =
        '''
Add-Type -AssemblyName System.Windows.Forms
\$dialog = New-Object System.Windows.Forms.FolderBrowserDialog
\$dialog.Description = 'Каталог хранения данных Medialog ФИАС'
\$dialog.ShowNewFolderButton = \$true
\$dialog.SelectedPath = '$selected'
if (\$dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  [Console]::Write(\$dialog.SelectedPath)
}
''';
    try {
      final result = await Process.run(
        'powershell.exe',
        [
          '-NoLogo',
          '-NoProfile',
          '-STA',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          script,
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      if (!mounted) return;
      if (result.exitCode == 0 && result.stdout.toString().trim().isNotEmpty) {
        _dataDirectoryController.text = result.stdout.toString().trim();
      } else if (result.exitCode != 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось выбрать каталог: ${result.stderr}'),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось открыть выбор каталога: $error')),
        );
      }
    }
  }

  Widget _buildGeneralSettings() => Padding(
    padding: const EdgeInsets.all(12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Каталог данных приложения',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _dataDirectoryController,
                decoration: const InputDecoration(
                  labelText: 'Путь к каталогу',
                  border: OutlineInputBorder(),
                  helperText: 'Здесь хранятся архивы, staging, SQLite, журналы и резервные копии.',
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Выбрать каталог',
              onPressed: Platform.isWindows ? _chooseDataDirectory : null,
              icon: const Icon(Icons.folder_open),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'При смене пути существующие файлы останутся в прежнем каталоге. '
          'Новый путь будет использоваться для следующих операций.',
          style: TextStyle(fontSize: 12),
        ),
        const Divider(height: 28),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _loadAdr,
          onChanged: (value) => setState(() => _loadAdr = value ?? false),
          title: const Text('Загружать данные в ADR_*'),
          subtitle: const Text(
            'Синхронизировать адресный классификатор Medialog.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const Divider(),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _useFiac,
          onChanged: (value) => setState(() => _useFiac = value ?? false),
          title: const Text('Использовать FIAC_*'),
          subtitle: const Text(
            'Если выключить, таблицы FIAC будут очищены после подтверждения. '
            'Пока очистка не завершена, приложение не обращается к FIAC.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const Divider(),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _removeKladr,
          onChanged: (value) => setState(() => _removeKladr = value ?? false),
          title: const Text('Удалить старый справочник KLADR'),
          subtitle: const Text(
            'Однократно очистить строки dbo.KLADR после подтверждения. '
            'Таблица и её структура останутся в базе.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const Divider(),
        DropdownButtonFormField<String>(
          initialValue: _hierarchyKind,
          decoration: const InputDecoration(
            labelText: 'Тип иерархии',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'municipal', child: Text('Муниципальная')),
            DropdownMenuItem(
              value: 'administrative',
              child: Text('Административная'),
            ),
          ],
          onChanged: (value) =>
              setState(() => _hierarchyKind = value ?? 'municipal'),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _backupMode,
          decoration: const InputDecoration(
            labelText: 'Резервирование перед загрузкой',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'none', child: Text('Без резервной копии')),
            DropdownMenuItem(
              value: 'adrBackup',
              child: Text('Копировать ADR_* в ADR_*_BACKUP'),
            ),
            DropdownMenuItem(
              value: 'sqlFile',
              child: Text('Резервная копия SQL Server'),
            ),
          ],
          onChanged: (value) => setState(() => _backupMode = value ?? 'none'),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _loggingLevel,
          decoration: const InputDecoration(
            labelText: 'Уровень журналирования',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'error', child: Text('Только ошибки')),
            DropdownMenuItem(value: 'info', child: Text('Подробный журнал')),
            DropdownMenuItem(value: 'none', child: Text('Не сохранять журнал')),
          ],
          onChanged: (value) => setState(() => _loggingLevel = value ?? 'info'),
        ),
        const SizedBox(height: 8),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _loadApartments,
          onChanged: (value) => setState(() => _loadApartments = value ?? true),
          title: const Text('Загружать квартиры (AS_APARTMENTS)'),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const Text(
          'Параметры резервирования и импорта будут применяться при '
          'реализации соответствующих этапов загрузчика.',
          style: TextStyle(fontSize: 12),
        ),
      ],
    ),
  );

  Widget _buildAutomaticUpdateSettings() => Padding(
    padding: const EdgeInsets.all(12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _scheduleEnabled,
          onChanged: (value) => setState(() => _scheduleEnabled = value),
          title: const Text('Автоматически обновлять локальный ГАР'),
          subtitle: const Text(
            'Ежедневный запуск фонового worker. Сейчас обновляется локальная '
            'SQLite-база приложения, таблицы ADR_* в SQL Server не меняются.',
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          enabled: _scheduleEnabled,
          title: const Text('Время запуска'),
          subtitle: Text(_scheduleTime.format(context)),
          trailing: const Icon(Icons.schedule),
          onTap: _scheduleEnabled ? _chooseScheduleTime : null,
        ),
        Padding(
          padding: const EdgeInsets.only(left: 16, bottom: 8),
          child: Text(
            !Platform.isWindows
                ? 'Планировщик доступен только в Windows.'
                : _scheduleStatusLoading
                ? 'Проверка состояния задачи в Планировщике Windows…'
                : _scheduleRegistered == true
                ? 'Задача найдена в Планировщике Windows.'
                : _scheduleRegistered == false
                ? 'Задача не зарегистрирована в Планировщике Windows.'
                : 'Не удалось определить состояние задачи.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        const Divider(height: 28),
        Text(
          'Регионы для установки',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        RegionSelectionPanel(
          downloadAllRegions: _downloadAllRegions,
          selectedRegionCodes: _selectedRegionCodes,
          onChanged: (allRegions, selectedCodes) {
            setState(() {
              _downloadAllRegions = allRegions;
              _selectedRegionCodes = selectedCodes;
            });
          },
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _verifyArchiveSha256,
          onChanged: (value) =>
              setState(() => _verifyArchiveSha256 = value ?? false),
          title: const Text('Проверять SHA-256 архива после загрузки'),
          subtitle: const Text(
            'Если отключить, полный архив не будет перечитан для расчёта SHA-256. '
            'Проверка ZIP/CRC и проверка XML продолжат выполняться.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _deleteUnusedArchiveFilesAfterSha,
          onChanged: (value) => setState(
            () => _deleteUnusedArchiveFilesAfterSha = value ?? false,
          ),
          title: const Text(
            'Удалять неиспользуемые файлы после проверки архива',
          ),
          subtitle: const Text(
            'До обработки XML из ZIP удаляются файлы невыбранных регионов и '
            'другие элементы, не используемые импортом. ZIP переписывается один раз.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<GarArchiveProcessingMode>(
          initialValue: _archiveProcessingMode,
          decoration: const InputDecoration(
            labelText: 'Очистка ZIP при обработке',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(
              value: GarArchiveProcessingMode.deleteXmlAfterEachImport,
              child: Text('Удалять XML из ZIP после его импорта (медленно)'),
            ),
            DropdownMenuItem(
              value: GarArchiveProcessingMode.deleteArchiveAfterAllImports,
              child: Text(
                'Удалить ZIP только после успешного импорта всех XML',
              ),
            ),
          ],
          onChanged: (value) => setState(
            () => _archiveProcessingMode =
                value ?? GarArchiveProcessingMode.deleteArchiveAfterAllImports,
          ),
        ),
        const SizedBox(height: 8),
        Text(switch (_archiveProcessingMode) {
          GarArchiveProcessingMode.deleteXmlAfterEachImport =>
            'После записи каждого XML в локальную базу он удаляется из ZIP. '
                'ZIP переписывается после каждого файла, поэтому этот режим медленнее.',
          GarArchiveProcessingMode.deleteArchiveAfterAllImports =>
            'ZIP не меняется во время импорта XML. Он удаляется целиком только '
                'после успешной обработки всех файлов.',
        }, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Настройки загрузки и хранения'),
    content: DefaultTabController(
      length: 2,
      child: SizedBox(
        width: 720,
        height: 650,
        child: Column(
          children: [
            const TabBar(
              tabs: [
                Tab(text: 'Основные'),
                Tab(text: 'Автообновление и регионы'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  SingleChildScrollView(child: _buildGeneralSettings()),
                  SingleChildScrollView(child: _buildAutomaticUpdateSettings()),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () async {
          final selectedPath = _dataDirectoryController.text.trim();
          if (selectedPath.isEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Укажите каталог данных.')),
            );
            return;
          }
          if (!_downloadAllRegions && _selectedRegionCodes.isEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Выберите хотя бы один регион или включите загрузку всех регионов.',
                ),
              ),
            );
            return;
          }
          try {
            final directory = Directory(selectedPath);
            await directory.create(recursive: true);
            if (!context.mounted) return;
            Navigator.pop(
              context,
              widget.initialSettings.copyWith(
                dataDirectory: directory.absolute.path,
                schedule: <String, Object?>{
                  'enabled': _scheduleEnabled,
                  'hour': _scheduleTime.hour,
                  'minute': _scheduleTime.minute,
                },
                loadAdr: _loadAdr,
                useFiac: _useFiac,
                removeKladr: _removeKladr,
                loadApartments: _loadApartments,
                verifyArchiveSha256: _verifyArchiveSha256,
                deleteUnusedArchiveFilesAfterSha:
                    _deleteUnusedArchiveFilesAfterSha,
                hierarchyKind: _hierarchyKind,
                backupMode: _backupMode,
                loggingLevel: _loggingLevel,
                downloadAllRegions: _downloadAllRegions,
                selectedRegionCodes: _selectedRegionCodes.toList()..sort(),
                archiveProcessingMode: _archiveProcessingMode,
              ),
            );
          } catch (error) {
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Не удалось создать каталог: $error')),
            );
          }
        },
        child: const Text('Сохранить'),
      ),
    ],
  );
}
