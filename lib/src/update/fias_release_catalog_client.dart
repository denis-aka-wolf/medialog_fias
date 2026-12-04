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

/// Клиент официального каталога выпусков ФИАС/ГАР ФНС России.
///
/// По умолчанию используется HTTPS-метод GetLastDownloadFileInfo.
/// Загрузку архива выполняет отдельный компонент.
class FiasReleaseCatalogClient implements FiasReleaseCatalog {
  FiasReleaseCatalogClient({
    Uri? endpoint,
    FiasCatalogJsonFetcher? fetchJson,
    this.timeout = const Duration(seconds: 30),
  })  : endpoint = endpoint ??
            Uri.https(
              'fias.nalog.ru',
              '/WebServices/Public/GetLastDownloadFileInfo',
            ),
        _fetchJson =
            fetchJson ?? ((uri) => _fetchFromNetwork(uri, timeout));

  final Uri endpoint;
  final Duration timeout;
  final FiasCatalogJsonFetcher _fetchJson;

  @override
  Future<FiasRelease?> findLatestRelease() async {
    final body = await _fetchJson(endpoint);
    if (body.trim().isEmpty || body.trim() == 'null') {
      return null;
    }

    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (error) {
      throw FiasReleaseCatalogException(
        'ФНС вернула некорректный JSON каталога выпусков: $error',
      );
    }

    if (decoded == null) return null;
    if (decoded is! Map) {
      throw const FiasReleaseCatalogException(
        'Неожиданный формат ответа каталога ФИАС: ожидался JSON-объект.',
      );
    }

    final values = <String, Object?>{
      for (final entry in decoded.entries)
        entry.key.toString().toLowerCase(): entry.value,
    };

    final id = _requiredString(values, 'versionid');
    final version = _optionalString(values, 'textversion') ?? id;
    final deltaUrl = _optionalString(values, 'garxmldeltaurl');
    final fullUrl = _optionalString(values, 'garxmlfullurl');

    final deltaUri =
        deltaUrl == null ? null : _parseDownloadUri(deltaUrl);
    final fullUri = fullUrl == null ? null : _parseDownloadUri(fullUrl);
    final selectedUri = deltaUri ?? fullUri;

    if (selectedUri == null) {
      throw const FiasReleaseCatalogException(
        'В ответе ФНС отсутствуют ссылки на XML-выгрузки ГАР.',
      );
    }

    final publishedAt = _parsePublishedAt(version, id);

    return FiasRelease(
      id: id,
      version: version,
      publishedAt: publishedAt,
      downloadUri: selectedUri,
      isDelta: deltaUri != null,
      fullDownloadUri: fullUri,
      deltaDownloadUri: deltaUri,
    );
  }

  static String _requiredString(
    Map<String, Object?> values,
    String key,
  ) {
    final value = _optionalString(values, key);
    if (value == null) {
      throw FiasReleaseCatalogException(
        'В ответе ФНС отсутствует обязательное поле $key.',
      );
    }
    return value;
  }

  static String? _optionalString(
    Map<String, Object?> values,
    String key,
  ) {
    final value = values[key];
    if (value == null) return null;
    final result = value.toString().trim();
    return result.isEmpty ? null : result;
  }

  static Uri _parseDownloadUri(String value) {
    final uri = Uri.tryParse(value);
    final host = uri?.host.toLowerCase() ?? '';
    final isOfficialHost =
        host == 'nalog.ru' || host.endsWith('.nalog.ru');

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
      final day = int.parse(dayFirst.group(1)!);
      final month = int.parse(dayFirst.group(2)!);
      final year = int.parse(dayFirst.group(3)!);
      return _validUtcDate(year, month, day);
    }

    final yearFirst =
        RegExp(r'(\d{4})-(\d{2})-(\d{2})').firstMatch(text);
    if (yearFirst != null) {
      final year = int.parse(yearFirst.group(1)!);
      final month = int.parse(yearFirst.group(2)!);
      final day = int.parse(yearFirst.group(3)!);
      return _validUtcDate(year, month, day);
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

  static Future<String> _fetchFromNetwork(
    Uri uri,
    Duration timeout,
  ) async {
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

      return await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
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
