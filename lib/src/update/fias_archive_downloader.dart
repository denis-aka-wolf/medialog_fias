import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import '../domain/fias_release.dart';
import 'update_contracts.dart';

typedef FiasDownloadProgress = void Function(int received, int? total);

/// Управление текущей сетевой загрузкой. Пауза сохраняет частичный файл,
/// отмена удаляет его вместе с метаданными.
class FiasDownloadControl {
  HttpClient? _client;
  bool _paused = false;
  bool _cancelled = false;

  bool get isPaused => _paused;
  bool get isCancelled => _cancelled;

  void _attach(HttpClient client) => _client = client;

  void _detach(HttpClient client) {
    if (identical(_client, client)) _client = null;
  }

  void pause() {
    if (_cancelled || _paused) return;
    _paused = true;
    _client?.close(force: true);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _client?.close(force: true);
  }
}

/// Загрузка остановлена пользователем на паузу. Частичный файл сохранён.
class FiasDownloadPausedException implements Exception {
  const FiasDownloadPausedException();
}

/// Загрузка отменена пользователем. Частичный файл удалён.
class FiasDownloadCancelledException implements Exception {
  const FiasDownloadCancelledException();
}

/// Ошибка скачивания или проверки ZIP-архива ФИАС/ГАР.
class FiasArchiveDownloadException implements Exception {
  const FiasArchiveDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Потоковая загрузка ZIP с проверкой HTTPS, размера и SHA-256.
///
/// Незавершённый файл и метаданные остаются в [storageDirectory], чтобы
/// следующая попытка могла продолжить загрузку через HTTP Range.
class FiasArchiveDownloader implements FiasReleaseSource {
  FiasArchiveDownloader({
    required this.catalog,
    required this.storageDirectory,
    this.timeout = const Duration(minutes: 30),
    this.maxDownloadBytes = 20 * 1024 * 1024 * 1024,
    this.maxRedirects = 5,
    this.progress,
    this.status,
    this.control,
    this.verifyArchiveSha256 = true,
    HttpClient Function()? httpClientFactory,
    void Function(Uri)? uriValidator,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _uriValidator = uriValidator ?? _validateUri {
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
  final void Function(String phase)? status;
  final FiasDownloadControl? control;
  final bool verifyArchiveSha256;
  final HttpClient Function() _httpClientFactory;
  final void Function(Uri) _uriValidator;

  @override
  Future<FiasRelease?> findLatestRelease() => catalog.findLatestRelease();

  @override
  Future<DownloadedPackage> download(FiasRelease release) async {
    _throwIfCancelled();
    _uriValidator(release.downloadUri);
    await storageDirectory.create(recursive: true);

    final cachedPackage = await _findCachedPackage(release);
    _throwIfCancelled();
    if (cachedPackage != null) {
      status?.call(
        cachedPackage.sha256 == null
            ? 'Используется локальный архив без проверки SHA-256'
            : 'Проверка архива ранее завершена; используется локальная копия',
      );
      return cachedPackage;
    }

    final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final partialFile = File(
      '${storageDirectory.path}${Platform.pathSeparator}$safeId.zip.part',
    );
    final metadataFile = File('${partialFile.path}.json');

    try {
      // A process may have stopped after the last network byte was written
      // but before the .part file was verified and renamed. A valid ZIP is
      // complete even when the server did not provide Content-Length.
      final completedPartial = await _finalizeCompletedPartial(
        release: release,
        partialFile: partialFile,
        metadataFile: metadataFile,
        safeId: safeId,
      );
      _throwIfCancelled();
      if (completedPartial != null) return completedPartial;

      // Cache/partial verification may have changed the visible phase. Reset
      // it explicitly before opening a network request.
      status?.call('Загрузка архива из сети');
      final result = await _downloadToFile(
        release.downloadUri,
        partialFile,
        metadataFile,
        control: control,
      );
      String? actualSha256;
      if (verifyArchiveSha256) {
        status?.call('Проверка SHA-256 архива');
        actualSha256 = (await _hashFile(partialFile)).toLowerCase();
        final expectedSha256 = release.sha256?.trim().toLowerCase();

        if (expectedSha256 != null &&
            expectedSha256.isNotEmpty &&
            actualSha256 != expectedSha256) {
          await partialFile.delete();
          if (await metadataFile.exists()) await metadataFile.delete();
          throw const FiasArchiveDownloadException(
            'Контрольная сумма SHA-256 архива не совпадает с опубликованной.',
          );
        }
      } else {
        status?.call('Проверка SHA-256 пропущена настройкой');
      }

      try {
        status?.call('Проверка целостности ZIP и CRC');
        await _verifyZip(partialFile);
        _throwIfCancelled();
      } on FiasArchiveDownloadException {
        await partialFile.delete();
        if (await metadataFile.exists()) await metadataFile.delete();
        rethrow;
      }

      final finalFile = File(_archivePathForDigest(safeId, actualSha256));
      if (await finalFile.exists()) {
        if (actualSha256 != null) {
          final existingDigest = await sha256.bind(finalFile.openRead()).first;
          if (existingDigest.toString().toLowerCase() != actualSha256) {
            throw const FiasArchiveDownloadException(
              'В каталоге загрузок уже существует файл с тем же именем, но другим содержимым.',
            );
          }
          await partialFile.delete();
          if (await metadataFile.exists()) await metadataFile.delete();
          final verifiedModifiedAt = await _storeVerificationMetadata(
            finalFile,
            release.id,
            actualSha256,
          );
          return DownloadedPackage(
            filePath: finalFile.path,
            byteLength: await finalFile.length(),
            sha256: actualSha256,
            verifiedModifiedAt: verifiedModifiedAt,
          );
        }
        await finalFile.delete();
        await deleteVerificationMetadata(finalFile);
      }

      final committedFile = await partialFile.rename(finalFile.path);
      if (await metadataFile.exists()) await metadataFile.delete();
      final verifiedModifiedAt = actualSha256 == null
          ? null
          : await _storeVerificationMetadata(
              committedFile,
              release.id,
              actualSha256,
            );
      if (actualSha256 == null) {
        await _storeSkippedShaMetadata(committedFile, release.id);
      }
      return DownloadedPackage(
        filePath: committedFile.path,
        byteLength: result.byteLength,
        sha256: actualSha256,
        verifiedModifiedAt: verifiedModifiedAt,
      );
    } on FiasDownloadPausedException {
      rethrow;
    } on FiasDownloadCancelledException {
      if (await partialFile.exists()) await partialFile.delete();
      if (await metadataFile.exists()) await metadataFile.delete();
      rethrow;
    } on TimeoutException {
      throw const FiasArchiveDownloadException(
        'Истекло время ожидания загрузки. Частичный файл сохранён, повторная попытка продолжит загрузку.',
      );
    } on FiasArchiveDownloadException {
      rethrow;
    } on SocketException catch (error) {
      throw FiasArchiveDownloadException(
        'Ошибка сети: $error. Частичный файл сохранён для продолжения.',
      );
    }
  }

  Future<DownloadedPackage?> _finalizeCompletedPartial({
    required FiasRelease release,
    required File partialFile,
    required File metadataFile,
    required String safeId,
  }) async {
    if (!await partialFile.exists()) return null;

    final length = await partialFile.length();
    if (length == 0 || length > maxDownloadBytes) return null;

    if (await metadataFile.exists()) {
      try {
        final metadata = _DownloadMetadata.decode(
          await metadataFile.readAsString(),
        );
        if (metadata.uri != release.downloadUri.toString()) return null;
      } on Object {
        return null;
      }
    }

    try {
      status?.call('Проверка целостности ZIP и CRC');
      await _verifyZip(partialFile);
      _throwIfCancelled();
    } on FiasArchiveDownloadException {
      return null;
    }

    String? digest;
    if (verifyArchiveSha256) {
      status?.call('Проверка SHA-256 ранее скачанного архива');
      digest = (await _hashFile(partialFile)).toLowerCase();
      final expectedSha = release.sha256?.trim().toLowerCase();
      if (expectedSha != null &&
          expectedSha.isNotEmpty &&
          digest != expectedSha) {
        if (await partialFile.exists()) await partialFile.delete();
        if (await metadataFile.exists()) await metadataFile.delete();
        throw const FiasArchiveDownloadException(
          'Контрольная сумма SHA-256 ранее скачанного архива не совпадает с опубликованной.',
        );
      }
    } else {
      status?.call('Проверка SHA-256 пропущена настройкой');
    }

    final finalFile = File(_archivePathForDigest(safeId, digest));
    if (await finalFile.exists()) {
      if (digest != null) {
        final existingDigest = (await _hashFile(finalFile)).toLowerCase();
        if (existingDigest != digest) {
          throw const FiasArchiveDownloadException(
            'В каталоге загрузок уже существует файл с тем же именем, но другим содержимым.',
          );
        }
        await partialFile.delete();
      } else {
        await finalFile.delete();
        await deleteVerificationMetadata(finalFile);
        await partialFile.rename(finalFile.path);
      }
    } else {
      await partialFile.rename(finalFile.path);
    }
    if (await metadataFile.exists()) await metadataFile.delete();
    final verifiedModifiedAt = digest == null
        ? null
        : await _storeVerificationMetadata(finalFile, release.id, digest);
    if (digest == null) {
      await _storeSkippedShaMetadata(finalFile, release.id);
    }

    return DownloadedPackage(
      filePath: finalFile.path,
      byteLength: length,
      sha256: digest,
      verifiedModifiedAt: verifiedModifiedAt,
    );
  }

  Future<DownloadedPackage?> _findCachedPackage(FiasRelease release) async {
    final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final expectedSha = release.sha256?.trim().toLowerCase();
    final prefix = '${safeId}_';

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

      final stat = await entity.stat();
      var digest = await _readVerificationMetadata(entity, release.id, stat);
      if (digest == null) {
        if (verifyArchiveSha256) {
          status?.call('Проверка SHA-256 ранее скачанного архива');
          digest = (await _hashFile(entity)).toLowerCase();
          try {
            status?.call('Проверка целостности ZIP и CRC');
            await _verifyZip(entity);
          } on FiasArchiveDownloadException {
            continue;
          }
        } else if (name != '${safeId}_unverified.zip' ||
            !await _readSkippedShaMetadata(entity, release.id, stat)) {
          continue;
        }
      }
      if (verifyArchiveSha256 &&
          digest != null &&
          expectedSha != null &&
          expectedSha.isNotEmpty &&
          digest != expectedSha) {
        continue;
      }

      final expectedName = digest == null
          ? '${safeId}_unverified.zip'
          : '$prefix${digest.substring(0, 16)}.zip';
      if (name != expectedName) continue;

      final currentStat = await entity.stat();
      if (stat.size != currentStat.size ||
          stat.modified != currentStat.modified) {
        throw const FiasArchiveDownloadException(
          'Архив изменился во время проверки целостности.',
        );
      }
      if (digest != null &&
          await _readVerificationMetadata(entity, release.id, currentStat) ==
              null) {
        await _writeVerificationMetadata(
          entity,
          release.id,
          digest,
          currentStat,
        );
      }
      return DownloadedPackage(
        filePath: entity.path,
        byteLength: currentStat.size,
        sha256: digest,
        verifiedModifiedAt: digest == null ? null : currentStat.modified,
      );
    }
    return null;
  }

  Future<_DownloadResult> _downloadToFile(
    Uri initialUri,
    File target,
    File metadataFile, {
    FiasDownloadControl? control,
  }) async {
    var uri = initialUri;
    var redirects = 0;
    var timedOut = false;
    var offset = await target.exists() ? await target.length() : 0;
    _DownloadMetadata? metadata;

    if (await metadataFile.exists()) {
      try {
        metadata = _DownloadMetadata.decode(await metadataFile.readAsString());
        if (metadata.uri != initialUri.toString()) {
          metadata = null;
          offset = 0;
          if (await target.exists()) await target.delete();
          await metadataFile.delete();
        }
      } catch (_) {
        metadata = null;
        offset = 0;
        if (await target.exists()) await target.delete();
        await metadataFile.delete();
      }
    } else if (offset > 0) {
      await target.delete();
      offset = 0;
    }

    final knownTotal = metadata?.totalBytes;
    if (offset > 0 && knownTotal != null && offset == knownTotal) {
      progress?.call(offset, knownTotal);
      return _DownloadResult(offset);
    }
    if (offset > 0 && knownTotal != null && offset > knownTotal) {
      offset = 0;
      await target.delete();
    }
    if (offset > 0 && metadata?.validator == null) {
      offset = 0;
      await target.delete();
    }

    var received = offset;
    progress?.call(received, knownTotal);
    final client = _httpClientFactory();
    control?._attach(client);
    final deadline = Timer(timeout, () {
      timedOut = true;
      client.close(force: true);
    });

    try {
      while (true) {
        _uriValidator(uri);
        final request = await client.getUrl(uri).timeout(timeout);
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/zip, application/octet-stream;q=0.9, */*;q=0.1',
        );
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'Medialog-FIAS-Loader/0.1',
        );

        final requestedOffset = offset;
        if (requestedOffset > 0) {
          request.headers.set(
            HttpHeaders.rangeHeader,
            'bytes=$requestedOffset-',
          );
          final validator = metadata?.validator;
          if (validator != null) {
            request.headers.set(HttpHeaders.ifRangeHeader, validator);
          }
        }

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

        final append =
            requestedOffset > 0 &&
            response.statusCode == HttpStatus.partialContent;

        if (requestedOffset > 0 && response.statusCode == HttpStatus.ok) {
          offset = 0;
          received = 0;
          metadata = null;
          if (await target.exists()) await target.delete();
        } else if (requestedOffset > 0 && !append) {
          await response.drain<void>();
          throw FiasArchiveDownloadException(
            'Сервер не смог продолжить загрузку (HTTP ${response.statusCode}). Частичный файл сохранён.',
          );
        } else if (requestedOffset == 0 &&
            response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          throw FiasArchiveDownloadException(
            'Сервер архива вернул HTTP ${response.statusCode}.',
          );
        }

        int? responseTotal;
        int? expectedResponseBytes;
        if (append) {
          final range = _parseContentRange(
            response.headers.value(HttpHeaders.contentRangeHeader),
          );
          final rangeTotal = range?.total;
          if (range == null ||
              range.start != requestedOffset ||
              range.end < range.start ||
              (rangeTotal != null &&
                  (range.end >= rangeTotal || range.end != rangeTotal - 1))) {
            await response.drain<void>();
            throw const FiasArchiveDownloadException(
              'Сервер вернул некорректный Content-Range; '
              'частичная загрузка сохранена.',
            );
          }
          responseTotal = range.total;
          expectedResponseBytes = range.end - range.start + 1;
          if (response.contentLength >= 0 &&
              response.contentLength != expectedResponseBytes) {
            await response.drain<void>();
            throw const FiasArchiveDownloadException(
              'Размер ответа не совпадает с Content-Range; '
              'частичная загрузка сохранена.',
            );
          }
        } else {
          responseTotal = response.contentLength >= 0
              ? response.contentLength
              : null;
          expectedResponseBytes = response.contentLength >= 0
              ? response.contentLength
              : null;
        }

        final responseEtag = response.headers.value(HttpHeaders.etagHeader);
        final lastModified = response.headers.value(
          HttpHeaders.lastModifiedHeader,
        );
        final responseValidator =
            responseEtag != null && !responseEtag.startsWith('W/')
            ? responseEtag
            : lastModified;
        final previousMetadata = metadata;
        if (append &&
            previousMetadata != null &&
            ((previousMetadata.validator != null &&
                    responseValidator != null &&
                    previousMetadata.validator != responseValidator) ||
                (previousMetadata.totalBytes != null &&
                    responseTotal != null &&
                    previousMetadata.totalBytes != responseTotal))) {
          await response.drain<void>();
          offset = 0;
          received = 0;
          metadata = null;
          if (await target.exists()) await target.delete();
          if (await metadataFile.exists()) await metadataFile.delete();
          progress?.call(0, null);
          continue;
        }

        final validator = responseValidator ?? metadata?.validator;
        final totalBytes =
            responseTotal ?? (append ? metadata?.totalBytes : null);
        await _writeMetadata(
          metadataFile,
          _DownloadMetadata(
            uri: initialUri.toString(),
            validator: validator,
            totalBytes: totalBytes,
          ),
        );

        if (totalBytes != null && totalBytes > maxDownloadBytes) {
          await response.drain<void>();
          throw FiasArchiveDownloadException(
            'Размер архива превышает лимит $maxDownloadBytes байт.',
          );
        }

        final sink = target.openWrite(
          mode: append ? FileMode.append : FileMode.write,
        );
        try {
          await for (final chunk in response.timeout(timeout)) {
            received += chunk.length;
            if (received > maxDownloadBytes) {
              throw FiasArchiveDownloadException(
                'Загружаемый архив превысил лимит $maxDownloadBytes байт.',
              );
            }
            sink.add(chunk);
            progress?.call(received, totalBytes);
          }
          await sink.flush();
          if (control?.isCancelled ?? false) {
            throw const FiasDownloadCancelledException();
          }
          if (control?.isPaused ?? false) {
            throw const FiasDownloadPausedException();
          }
        } finally {
          await sink.close();
        }

        if (expectedResponseBytes != null &&
            received != offset + expectedResponseBytes) {
          throw const FiasArchiveDownloadException(
            'Соединение прервано: частичный файл сохранён. '
            'Повторная попытка продолжит загрузку.',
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
      if (control?.isCancelled ?? false) {
        throw const FiasDownloadCancelledException();
      }
      if (control?.isPaused ?? false) {
        throw const FiasDownloadPausedException();
      }
      if (timedOut) {
        throw const FiasArchiveDownloadException(
          'Истекло время ожидания. Частичный файл сохранён.',
        );
      }
      throw FiasArchiveDownloadException(
        'Ошибка сети: $error. Частичный файл сохранён.',
      );
    } on HttpException catch (error) {
      if (control?.isCancelled ?? false) {
        throw const FiasDownloadCancelledException();
      }
      if (control?.isPaused ?? false) {
        throw const FiasDownloadPausedException();
      }
      throw FiasArchiveDownloadException(
        'Ошибка HTTP: $error. Частичный файл сохранён.',
      );
    } on TimeoutException {
      if (control?.isCancelled ?? false) {
        throw const FiasDownloadCancelledException();
      }
      if (control?.isPaused ?? false) {
        throw const FiasDownloadPausedException();
      }
      throw const FiasArchiveDownloadException(
        'Истекло время ожидания сервера. Частичный файл сохранён.',
      );
    } finally {
      deadline.cancel();
      control?._detach(client);
      client.close(force: true);
    }
  }

  static _ContentRange? _parseContentRange(String? value) {
    if (value == null) return null;
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$').firstMatch(value);
    if (match == null) return null;
    return _ContentRange(
      start: int.parse(match.group(1)!),
      end: int.parse(match.group(2)!),
      total: match.group(3) == '*' ? null : int.parse(match.group(3)!),
    );
  }

  static Future<void> _writeMetadata(
    File file,
    _DownloadMetadata metadata,
  ) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(metadata.toJson()), flush: true);
    if (await file.exists()) await file.delete();
    await temporary.rename(file.path);
  }

  Future<String> _hashFile(File file) async {
    _throwIfCancelled();
    final length = await file.length();
    var processed = 0;
    progress?.call(0, length);
    final stream = file.openRead().transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          _throwIfCancelled();
          processed += chunk.length;
          progress?.call(processed, length);
          sink.add(chunk);
        },
      ),
    );
    final digest = await sha256.bind(stream).first;
    _throwIfCancelled();
    return digest.toString();
  }

  void _throwIfCancelled() {
    if (control?.isCancelled ?? false) {
      throw const FiasDownloadCancelledException();
    }
  }

  Future<String?> _readVerificationMetadata(
    File archive,
    String releaseId,
    FileStat stat,
  ) async {
    final metadataFile = verificationMetadataFile(archive);
    if (!await metadataFile.exists()) return null;
    try {
      final decoded = jsonDecode(await metadataFile.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != 1 ||
          decoded['releaseId'] != releaseId ||
          decoded['byteLength'] != stat.size ||
          decoded['modifiedAtMicros'] != stat.modified.microsecondsSinceEpoch) {
        return null;
      }
      final digest = decoded['sha256'];
      if (digest is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
        return null;
      }
      return digest;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  Future<DateTime> _storeVerificationMetadata(
    File archive,
    String releaseId,
    String digest,
  ) async {
    final stat = await archive.stat();
    await _writeVerificationMetadata(archive, releaseId, digest, stat);
    return stat.modified;
  }

  Future<void> _writeVerificationMetadata(
    File archive,
    String releaseId,
    String digest,
    FileStat stat,
  ) async {
    final metadataFile = verificationMetadataFile(archive);
    final temporaryFile = File('${metadataFile.path}.tmp');
    await temporaryFile.writeAsString(
      jsonEncode({
        'version': 1,
        'releaseId': releaseId,
        'byteLength': stat.size,
        'modifiedAtMicros': stat.modified.microsecondsSinceEpoch,
        'sha256': digest,
      }),
      flush: true,
    );
    if (await metadataFile.exists()) await metadataFile.delete();
    await temporaryFile.rename(metadataFile.path);
  }

  Future<bool> _readSkippedShaMetadata(
    File archive,
    String releaseId,
    FileStat stat,
  ) async {
    final metadataFile = skippedShaMetadataFile(archive);
    if (!await metadataFile.exists()) return false;
    try {
      final decoded = jsonDecode(await metadataFile.readAsString());
      return decoded is Map<String, dynamic> &&
          decoded['version'] == 1 &&
          decoded['releaseId'] == releaseId &&
          decoded['byteLength'] == stat.size &&
          decoded['modifiedAtMicros'] == stat.modified.microsecondsSinceEpoch;
    } on FormatException {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> _storeSkippedShaMetadata(File archive, String releaseId) async {
    final stat = await archive.stat();
    final metadataFile = skippedShaMetadataFile(archive);
    final temporaryFile = File('${metadataFile.path}.tmp');
    await temporaryFile.writeAsString(
      jsonEncode({
        'version': 1,
        'releaseId': releaseId,
        'byteLength': stat.size,
        'modifiedAtMicros': stat.modified.microsecondsSinceEpoch,
      }),
      flush: true,
    );
    if (await metadataFile.exists()) await metadataFile.delete();
    await temporaryFile.rename(metadataFile.path);
  }

  static File verificationMetadataFile(File archive) =>
      File('${archive.path}.verified.json');

  static File skippedShaMetadataFile(File archive) =>
      File('${archive.path}.sha-skipped.json');

  static Future<void> deleteVerificationMetadata(File archive) async {
    for (final metadataFile in [
      verificationMetadataFile(archive),
      skippedShaMetadataFile(archive),
    ]) {
      if (await metadataFile.exists()) await metadataFile.delete();
    }
  }

  String _archivePathForDigest(String safeId, String? digest) =>
      '${storageDirectory.path}${Platform.pathSeparator}'
      '${digest == null ? '${safeId}_unverified' : '${safeId}_${digest.substring(0, 16)}'}.zip';

  static Future<void> _verifyZip(File file) async {
    try {
      await Isolate.run(() => _verifyZipSync(file.path));
    } on FiasArchiveDownloadException {
      rethrow;
    } catch (error) {
      throw FiasArchiveDownloadException(
        'ZIP-архив повреждён или не прошёл проверку CRC: $error',
      );
    }
  }

  static void _verifyZipSync(String filePath) {
    InputFileStream? input;
    try {
      input = InputFileStream(filePath);
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.isEmpty || !archive.any((entry) => entry.isFile)) {
        throw const FiasArchiveDownloadException(
          'Загруженный файл не является непустым ZIP-архивом.',
        );
      }
    } finally {
      input?.closeSync();
    }
  }

  static Future<Map<String, FiasPartialDownload>> findPartialDownloads(
    Directory directory,
  ) async {
    final result = <String, FiasPartialDownload>{};
    if (!await directory.exists()) return result;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.zip.part')) continue;
      final fileName = entity.uri.pathSegments.last;
      final releaseId = fileName.substring(
        0,
        fileName.length - '.zip.part'.length,
      );
      try {
        final bytes = await entity.length();
        final metadataFile = File('${entity.path}.json');
        final metadata = await metadataFile.exists()
            ? _DownloadMetadata.decode(await metadataFile.readAsString())
            : null;
        result[releaseId] = FiasPartialDownload(
          releaseId: releaseId,
          filePath: entity.path,
          receivedBytes: bytes,
          totalBytes: metadata?.totalBytes,
          canResume: metadata?.validator != null,
        );
      } on FileSystemException {
        // Файл мог исчезнуть во время сканирования.
      } on FormatException {
        result[releaseId] = FiasPartialDownload(
          releaseId: releaseId,
          filePath: entity.path,
          receivedBytes: await entity.length(),
          canResume: false,
        );
      }
    }
    return result;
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

class FiasPartialDownload {
  const FiasPartialDownload({
    required this.releaseId,
    required this.filePath,
    required this.receivedBytes,
    this.totalBytes,
    this.canResume = false,
  });

  final String releaseId;
  final String filePath;
  final int receivedBytes;
  final int? totalBytes;
  final bool canResume;

  int? get remainingBytes => totalBytes == null
      ? null
      : (totalBytes! - receivedBytes).clamp(0, totalBytes!).toInt();
}

class _DownloadMetadata {
  const _DownloadMetadata({
    required this.uri,
    required this.validator,
    required this.totalBytes,
  });

  final String uri;
  final String? validator;
  final int? totalBytes;

  Map<String, Object?> toJson() => {
    'uri': uri,
    'validator': validator,
    'totalBytes': totalBytes,
  };

  factory _DownloadMetadata.decode(String source) {
    Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException {
      // Ранние версии сохраняли URL и валидатор двумя строками.
    }
    if (decoded is Map<String, dynamic>) {
      return _DownloadMetadata(
        uri: decoded['uri'] as String,
        validator: decoded['validator'] as String?,
        totalBytes: decoded['totalBytes'] as int?,
      );
    }
    final lines = source.split('\n');
    if (lines.length < 2 || lines.first.isEmpty) {
      throw const FormatException('Некорректные метаданные загрузки.');
    }
    return _DownloadMetadata(
      uri: lines[0],
      validator: lines[1].isEmpty ? null : lines[1],
      totalBytes: null,
    );
  }
}

class _ContentRange {
  const _ContentRange({required this.start, required this.end, this.total});

  final int start;
  final int end;
  final int? total;
}

class _DownloadResult {
  const _DownloadResult(this.byteLength);

  final int byteLength;
}
