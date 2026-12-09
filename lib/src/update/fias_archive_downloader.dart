// ignore_for_file: prefer_interpolation_to_compose_strings

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../domain/fias_release.dart';
import 'update_contracts.dart';

typedef FiasDownloadProgress = void Function(int received, int? total);

/// Ошибка скачивания или проверки ZIP-архива ФИАС/ГАР.
class FiasArchiveDownloadException implements Exception {
  const FiasArchiveDownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Потоковая загрузка ZIP с проверкой HTTPS, размера и SHA-256.
class FiasArchiveDownloader implements FiasReleaseSource {
  FiasArchiveDownloader({
    required this.catalog,
    required this.storageDirectory,
    this.timeout = const Duration(minutes: 30),
    this.maxDownloadBytes = 20 * 1024 * 1024 * 1024,
    this.maxRedirects = 5,
    this.progress,
    HttpClient Function()? httpClientFactory,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new {
    if (maxDownloadBytes <= 0) {
      throw ArgumentError.value(maxDownloadBytes, 'maxDownloadBytes');
    }
    if (maxRedirects < 0) {
      throw ArgumentError.value(maxRedirects, 'maxRedirects');
    }
  }

  final FiasReleaseCatalog catalog;
  final Directory storageDirectory;
  final Duration timeout;
  final int maxDownloadBytes;
  final int maxRedirects;
  final FiasDownloadProgress? progress;
  final HttpClient Function() _httpClientFactory;

  @override
  Future<FiasRelease?> findLatestRelease() => catalog.findLatestRelease();

  @override
  Future<DownloadedPackage> download(FiasRelease release) async {
    _validateUri(release.downloadUri);
    await storageDirectory.create(recursive: true);
    final cachedPackage = await _findCachedPackage(release);
    if (cachedPackage != null) return cachedPackage;
    final tempDirectory = await storageDirectory.createTemp('.fias_download_');
    final partFile = File(
      '${tempDirectory.path}${Platform.pathSeparator}package.part',
    );

    try {
      final result = await _downloadToFile(release.downloadUri, partFile);
      final digest = await sha256.bind(partFile.openRead()).first;
      final actualSha256 = digest.toString().toLowerCase();
      final expectedSha256 = release.sha256?.trim().toLowerCase();

      if (expectedSha256 != null &&
          expectedSha256.isNotEmpty &&
          actualSha256 != expectedSha256) {
        throw const FiasArchiveDownloadException(
          'Контрольная сумма SHA-256 архива не совпадает с опубликованной.',
        );
      }

      final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final finalFile = File(
        '${storageDirectory.path}${Platform.pathSeparator}'
        '${safeId}_${actualSha256.substring(0, 16)}.zip',
      );

      if (await finalFile.exists()) {
        final existingDigest = await sha256.bind(finalFile.openRead()).first;
        if (existingDigest.toString().toLowerCase() == actualSha256) {
          return DownloadedPackage(
            filePath: finalFile.path,
            byteLength: await finalFile.length(),
            sha256: actualSha256,
          );
        }
        throw const FiasArchiveDownloadException(
          'В каталоге загрузок уже существует файл с тем же именем, '
          'но другим содержимым.',
        );
      }

      final committedFile = await partFile.rename(finalFile.path);
      return DownloadedPackage(
        filePath: committedFile.path,
        byteLength: result.byteLength,
        sha256: actualSha256,
      );
    } on TimeoutException {
      throw const FiasArchiveDownloadException(
        'Истекло время ожидания загрузки архива ФИАС/ГАР.',
      );
    } on FiasArchiveDownloadException {
      rethrow;
    } on SocketException catch (error) {
      throw FiasArchiveDownloadException(
        'Ошибка сети при загрузке архива ФИАС/ГАР: $error',
      );
    } finally {
      if (await tempDirectory.exists()) {
        await tempDirectory.delete(recursive: true);
      }
    }
  }

  Future<DownloadedPackage?> _findCachedPackage(FiasRelease release) async {
    final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final expectedSha = release.sha256?.trim().toLowerCase();
    final prefix = safeId + '_';
    await for (final entity in storageDirectory.list(followLinks: false)) {
      if (entity is! File ||
          await FileSystemEntity.type(entity.path, followLinks: false) !=
              FileSystemEntityType.file) {
        continue;
      }
      final name = entity.uri.pathSegments.last;
      if (!name.startsWith(prefix) || !name.toLowerCase().endsWith('.zip')) {
        continue;
      }
      final digest = (await sha256.bind(entity.openRead()).first)
          .toString()
          .toLowerCase();
      if (expectedSha != null &&
          expectedSha.isNotEmpty &&
          digest != expectedSha) {
        continue;
      }
      final expectedName = prefix + digest.substring(0, 16) + '.zip';
      if (name != expectedName) continue;
      return DownloadedPackage(
        filePath: entity.path,
        byteLength: await entity.length(),
        sha256: digest,
      );
    }
    return null;
  }

  Future<_DownloadResult> _downloadToFile(Uri initialUri, File target) async {
    final client = _httpClientFactory();
    var uri = initialUri;
    var redirects = 0;
    var received = 0;
    var timedOut = false;
    final deadline = Timer(timeout, () {
      timedOut = true;
      client.close(force: true);
    });
    try {
      while (true) {
        _validateUri(uri);
        final request = await client.getUrl(uri).timeout(timeout);
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/zip, application/octet-stream;q=0.9, */*;q=0.1',
        );
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'Medialog-FIAS-Loader/0.1',
        );

        final response = await request.close().timeout(timeout);
        if (_isRedirect(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null || redirects >= maxRedirects) {
            throw const FiasArchiveDownloadException(
              'Сервер вернул недопустимую цепочку перенаправлений.',
            );
          }
          uri = uri.resolve(location);
          redirects++;
          continue;
        }

        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          throw FiasArchiveDownloadException(
            'Сервер архива вернул HTTP ${response.statusCode}.',
          );
        }

        final contentLength = response.contentLength;
        if (contentLength > maxDownloadBytes) {
          await response.drain<void>();
          throw FiasArchiveDownloadException(
            'Размер архива превышает установленный лимит '
            '$maxDownloadBytes байт.',
          );
        }

        final sink = target.openWrite();
        try {
          await for (final chunk in response.timeout(timeout)) {
            received += chunk.length;
            if (received > maxDownloadBytes) {
              throw FiasArchiveDownloadException(
                'Загружаемый архив превысил лимит '
                '$maxDownloadBytes байт.',
              );
            }
            sink.add(chunk);
            progress?.call(received, contentLength >= 0 ? contentLength : null);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (contentLength >= 0 && received != contentLength) {
          throw const FiasArchiveDownloadException(
            'Загруженный файл имеет неполный размер.',
          );
        }
        if (received == 0) {
          throw const FiasArchiveDownloadException(
            'Сервер вернул пустой архив.',
          );
        }
        return _DownloadResult(received);
      }
    } on FiasArchiveDownloadException {
      rethrow;
    } on SocketException catch (error) {
      if (timedOut) {
        throw const FiasArchiveDownloadException(
          'Истекло общее время ожидания загрузки архива.',
        );
      }
      throw FiasArchiveDownloadException('Ошибка сети: $error');
    } on HttpException catch (error) {
      throw FiasArchiveDownloadException(
        'Сервер завершил HTTP-запрос с ошибкой: $error',
      );
    } on TimeoutException {
      throw const FiasArchiveDownloadException(
        'Истекло время ожидания ответа сервера архива.',
      );
    } finally {
      deadline.cancel();
      client.close(force: true);
    }
  }

  static bool _isRedirect(int statusCode) =>
      statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;

  static void _validateUri(Uri uri) {
    final host = uri.host.toLowerCase();
    final officialHost = host == 'nalog.ru' || host.endsWith('.nalog.ru');
    if (!uri.isAbsolute ||
        uri.scheme.toLowerCase() != 'https' ||
        !officialHost ||
        uri.userInfo.isNotEmpty) {
      throw const FiasArchiveDownloadException(
        'Загрузка разрешена только по HTTPS с официального домена nalog.ru.',
      );
    }
  }
}

class _DownloadResult {
  const _DownloadResult(this.byteLength);
  final int byteLength;
}
