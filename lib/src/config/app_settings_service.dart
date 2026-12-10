import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_settings.dart';
import 'windows_dpapi.dart';

/// One configuration store shared by the Flutter client and the Dart worker.
class AppSettingsService {
  AppSettingsService({Directory? directory}) : this._withDirectory(directory);

  AppSettingsService._withDirectory(this._directory);

  final Directory? _directory;

  static const settingsFileName = 'settings.json';
  static const credentialsFileName = 'credentials.dpapi';
  static const windowsCredentialsFileName = 'windows_credentials.dpapi';

  Future<Directory> get directory async {
    final supplied = _directory;
    if (supplied != null) return supplied;

    final environment = Platform.environment;
    final appData = environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return Directory('$appData\\Medialog\\Fias');
    }
    final configHome = environment['XDG_CONFIG_HOME'];
    if (configHome != null && configHome.isNotEmpty) {
      return Directory('$configHome/medialog_fias');
    }
    final home = environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return Directory('$home/.config/medialog_fias');
    }
    throw StateError(
      'Не удалось определить каталог пользовательских настроек.',
    );
  }

  /// Root directory for GAR archives, local datasets, logs and backups.
  /// Settings and encrypted credentials remain in the per-user config folder.
  Future<Directory> get dataDirectory async {
    final configured = (await load()).dataDirectory.trim();
    if (configured.isNotEmpty) return Directory(configured);

    final environment = Platform.environment;
    if (Platform.isWindows) {
      final localAppData = environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        return Directory('$localAppData\\MedialogFias');
      }
    }
    final dataHome = environment['XDG_DATA_HOME'];
    if (dataHome != null && dataHome.isNotEmpty) {
      return Directory('$dataHome/medialog_fias');
    }
    final home = environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return Directory('$home/.local/share/medialog_fias');
    }
    throw StateError('Не удалось определить каталог данных приложения.');
  }

  Future<File> get _settingsFile async =>
      File('${(await directory).path}/$settingsFileName');

  Future<File> get _credentialsFile async =>
      File('${(await directory).path}/$credentialsFileName');

  Future<File> get _windowsCredentialsFile async =>
      File('${(await directory).path}/$windowsCredentialsFileName');

  Future<bool> get hasSavedSettings async => (await _settingsFile).exists();

  Future<AppSettings> load() async {
    final file = await _settingsFile;
    if (!await file.exists()) return const AppSettings();
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) {
      throw const FormatException(
        'Файл настроек должен содержать JSON-объект.',
      );
    }
    final json = decoded.cast<String, Object?>();
    final settings = AppSettings.fromJson(json);
    if (!json.containsKey('useFiac') && !settings.useFiac) {
      // Settings created by older releases did not know about the FIAC
      // switch. Treat the first upgraded run as opt-out and clean old FIAC.
      return settings.copyWith(fiacCleanupPending: true);
    }
    return settings;
  }

  /// Saves settings while preserving unfinished FIAC and KLADR cleanup requests.
  ///
  /// Turning FIAC off after it was enabled creates a durable cleanup marker.
  /// This prevents a worker restart or an application crash from silently
  /// leaving old FIAC rows available to later application operations.
  Future<void> save(AppSettings settings) async {
    var effective = settings;
    if (!await hasSavedSettings) {
      // FIAC is opt-in. On first configuration, schedule cleanup so an
      // existing Medialog database cannot retain an unnoticed old FIAC copy.
      if (!settings.useFiac) {
        effective = effective.copyWith(fiacCleanupPending: true);
      }
      if (settings.removeKladr) {
        effective = effective.copyWith(kladrCleanupPending: true);
      }
    } else {
      final previous = await load();
      if (settings.useFiac) {
        // Explicitly opting back in cancels any cleanup request created while
        // FIAC was disabled. Never clear FIAC after the user re-enabled it.
        effective = effective.copyWith(fiacCleanupPending: false);
      } else if (previous.fiacCleanupPending ||
          (previous.useFiac && !settings.useFiac)) {
        effective = effective.copyWith(fiacCleanupPending: true);
      }
      if (previous.kladrCleanupPending ||
          (!previous.removeKladr && settings.removeKladr)) {
        effective = effective.copyWith(kladrCleanupPending: true);
      }
    }
    await _writeSettings(effective);
  }

  /// Call only after the FIAC clearing transaction has committed successfully.
  Future<void> markFiacCleanupCompleted() async {
    final current = await load();
    if (!current.fiacCleanupPending) return;
    await _writeSettings(current.copyWith(fiacCleanupPending: false));
  }

  /// Acknowledge KLADR cleanup only after its SQL transaction commits.
  Future<void> markKladrCleanupCompleted() async {
    final current = await load();
    if (!current.kladrCleanupPending) return;
    await _writeSettings(current.copyWith(kladrCleanupPending: false));
  }

  Future<void> _writeSettings(AppSettings settings) async {
    final dir = await directory;
    await dir.create(recursive: true);
    final file = await _settingsFile;
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      const JsonEncoder.withIndent('  ').convert(settings.toJson()),
      flush: true,
    );
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
  }

  Future<void> savePassword(String password) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Защищённое хранилище пароля доступно в Windows.');
    }
    final dir = await directory;
    await dir.create(recursive: true);
    final encrypted = WindowsDpapi.protect(
      Uint8List.fromList(utf8.encode(password)),
    );
    await (await _credentialsFile).writeAsBytes(encrypted, flush: true);
  }

  Future<String?> loadPassword() async {
    final file = await _credentialsFile;
    if (!await file.exists()) return null;
    final encrypted = await file.readAsBytes();
    final clear = WindowsDpapi.unprotect(Uint8List.fromList(encrypted));
    return utf8.decode(clear);
  }

  Future<void> saveWindowsPassword(String password) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Защищённое хранилище пароля доступно в Windows.');
    }
    final dir = await directory;
    await dir.create(recursive: true);
    final encrypted = WindowsDpapi.protect(
      Uint8List.fromList(utf8.encode(password)),
    );
    await (await _windowsCredentialsFile).writeAsBytes(encrypted, flush: true);
  }

  Future<String?> loadWindowsPassword() async {
    final file = await _windowsCredentialsFile;
    if (!await file.exists()) return null;
    final encrypted = await file.readAsBytes();
    final clear = WindowsDpapi.unprotect(Uint8List.fromList(encrypted));
    return utf8.decode(clear);
  }

  Future<void> clearWindowsPassword() async {
    final file = await _windowsCredentialsFile;
    if (await file.exists()) await file.delete();
  }

  Future<void> clearPassword() async {
    final file = await _credentialsFile;
    if (await file.exists()) await file.delete();
  }
}
