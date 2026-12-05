import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../domain/fias_release.dart';
import 'update_contracts.dart';

typedef FiasCatalogJsonFetcher = Future<String> Function(Uri uri);

/// Ошибка получения или разбора каталога выпусков ФИАС/ГАР.
class FiasReleaseCatalogException implements Exception {
  const FiasReleaseCatalogException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Клиент каталога выпусков ФНС: последний выпуск и полная история.
class FiasReleaseCatalogClient
    implements FiasReleaseCatalog, FiasReleaseHistoryCatalog {
  FiasReleaseCatalogClient({
    Uri? endpoint,
    Uri? historyEndpoint,
    FiasCatalogJsonFetcher? fetchJson,
    this.timeout = const Duration(seconds: 30),
  }) : endpoint =
           endpoint ??
           Uri.https(
             'fias.nalog.ru',
             '/WebServices/Public/GetLastDownloadFileInfo',
           ),
       historyEndpoint =
           historyEndpoint ??
           Uri.https(
             'fias.nalog.ru',
             '/WebServices/Public/GetAllDownloadFileInfo',
           ),
       _fetchJson = fetchJson ?? ((uri) => _fetchFromNetwork(uri, timeout));

  final Uri endpoint;
  final Uri historyEndpoint;
  final Duration timeout;
  final FiasCatalogJsonFetcher _fetchJson;

  @override
  Future<FiasRelease?> findLatestRelease() async {
    final body = await _fetchJson(endpoint);
    if (body.trim().isEmpty || body.trim() == 'null') return null;
    final decoded = _decodeJson(body);
    if (decoded == null) return null;
    if (decoded is! Map) {
      throw const FiasReleaseCatalogException(
        'Неожиданный формат ответа каталога ФИАС: ожидался JSON-объект.',
      );
    }
    return _parseRelease(decoded);
  }

  /// Возвращает опубликованные выпуски, отсортированные по VersionId.
  /// Само наличие истории ещё не доказывает непрерывность цепочки дельт.
  @override
  Future<List<FiasRelease>> findReleaseHistory() async {
    final body = await _fetchJson(historyEndpoint);
    if (body.trim().isEmpty || body.trim() == 'null') return const [];
    final decoded = _decodeJson(body);
    if (decoded == null) return const [];
    if (decoded is! List) {
      throw const FiasReleaseCatalogException(
        'Неожиданный формат истории ФИАС: ожидался JSON-массив выпусков.',
      );
    }

    final releases = <FiasRelease>[];
    for (var index = 0; index < decoded.length; index++) {
      final item = decoded[index];
      if (item is! Map) {
        throw FiasReleaseCatalogException(
          'Некорректная запись истории ФИАС с индексом $index.',
        );
      }
      releases.add(_parseRelease(item));
    }
    releases.sort((a, b) => BigInt.parse(a.id).compareTo(BigInt.parse(b.id)));
    for (var i = 1; i < releases.length; i++) {
      if (releases[i - 1].id == releases[i].id) {
        throw FiasReleaseCatalogException(
          'История ФИАС содержит повторяющийся VersionId ${releases[i].id}.',
        );
      }
    }
    return List.unmodifiable(releases);
  }

  static Object? _decodeJson(String body) {
    try {
      return jsonDecode(body);
    } on FormatException catch (error) {
      throw FiasReleaseCatalogException(
        'ФНС вернула некорректный JSON каталога выпусков: $error',
      );
    }
  }

  static FiasRelease _parseRelease(Map<dynamic, dynamic> decoded) {
    final values = <String, Object?>{
      for (final entry in decoded.entries)
        entry.key.toString().toLowerCase(): entry.value,
    };
    final id = _requiredString(values, 'versionid');
    final numericId = BigInt.tryParse(id);
    if (numericId == null || numericId.isNegative) {
      throw FiasReleaseCatalogException(
        'ФНС вернула некорректный VersionId: $id.',
      );
    }

    final version = _optionalString(values, 'textversion') ?? id;
    final deltaUrl = _optionalString(values, 'garxmldeltaurl');
    final fullUrl = _optionalString(values, 'garxmlfullurl');
    final deltaUri = deltaUrl == null ? null : _parseDownloadUri(deltaUrl);
    final fullUri = fullUrl == null ? null : _parseDownloadUri(fullUrl);
    final selectedUri = deltaUri ?? fullUri;
    if (selectedUri == null) {
      throw const FiasReleaseCatalogException(
        'В ответе ФНС отсутствуют ссылки на XML-выгрузки ГАР.',
      );
    }

    return FiasRelease(
      id: id,
      version: version,
      publishedAt: _parsePublishedAt(version, id),
      downloadUri: selectedUri,
      isDelta: deltaUri != null,
      fullDownloadUri: fullUri,
      deltaDownloadUri: deltaUri,
    );
  }

  static String _requiredString(Map<String, Object?> values, String key) {
    final value = _optionalString(values, key);
    if (value == null) {
      throw FiasReleaseCatalogException(
        'В ответе ФНС отсутствует обязательное поле $key.',
      );
    }
    return value;
  }

  static String? _optionalString(Map<String, Object?> values, String key) {
    final value = values[key];
    if (value == null) return null;
    final result = value.toString().trim();
    return result.isEmpty ? null : result;
  }

  static Uri _parseDownloadUri(String value) {
    final uri = Uri.tryParse(value);
    final host = uri?.host.toLowerCase() ?? '';
    final isOfficialHost = host == 'nalog.ru' || host.endsWith('.nalog.ru');
    if (uri == null ||
        !uri.isAbsolute ||
        uri.scheme.toLowerCase() != 'https' ||
        !isOfficialHost ||
        uri.userInfo.isNotEmpty) {
      throw const FiasReleaseCatalogException(
        'ФНС вернула недопустимый адрес архива. Разрешены только HTTPS-ссылки '
        'на домене nalog.ru.',
      );
    }
    return uri;
  }

  static DateTime _parsePublishedAt(String version, String id) {
    final text = '$version $id';
    final dayFirst = RegExp(r'(\d{1,2})[.\-/](\d{1,2})[.\-/](\d{4})')
        .firstMatch(text);
    if (dayFirst != null) {
      return _validUtcDate(
        int.parse(dayFirst.group(3)!),
        int.parse(dayFirst.group(2)!),
        int.parse(dayFirst.group(1)!),
      );
    }
    final yearFirst = RegExp(r'(\d{4})-(\d{2})-(\d{2})').firstMatch(text);
    if (yearFirst != null) {
      return _validUtcDate(
        int.parse(yearFirst.group(1)!),
        int.parse(yearFirst.group(2)!),
        int.parse(yearFirst.group(3)!),
      );
    }
    throw const FiasReleaseCatalogException(
      'Не удалось определить дату выпуска из TextVersion/VersionId.',
    );
  }

  static DateTime _validUtcDate(int year, int month, int day) {
    final date = DateTime.utc(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      throw const FiasReleaseCatalogException(
        'ФНС вернула некорректную дату выпуска.',
      );
    }
    return date;
  }

  static Future<String> _fetchFromNetwork(Uri uri, Duration timeout) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Medialog-FIAS-Loader/0.1',
      );
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw FiasReleaseCatalogException(
          'Сервер ФНС вернул HTTP ${response.statusCode}.',
        );
      }
      return await response.transform(utf8.decoder).join().timeout(timeout);
    } on FiasReleaseCatalogException {
      rethrow;
    } on SocketException catch (error) {
      throw FiasReleaseCatalogException(
        'Не удалось подключиться к каталогу ФИАС: $error',
      );
    } on TimeoutException {
      throw const FiasReleaseCatalogException(
        'Истекло время ожидания ответа каталога ФИАС.',
      );
    } finally {
      client.close(force: true);
    }
  }
}
