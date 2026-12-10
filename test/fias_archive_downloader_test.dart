import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

class _Catalog implements FiasReleaseCatalog {
  @override
  Future<FiasRelease?> findLatestRelease() async => null;
}

Future<List<int>> _zipBytes() async {
  final archive = Archive()
    ..addFile(
      ArchiveFile('payload.txt', 12, List<int>.generate(12, (i) => 65 + i)),
    );
  return ZipEncoder().encode(archive);
}

FiasRelease _release({
  required String id,
  required Uri uri,
  required bool delta,
  String? sha256,
}) {
  return FiasRelease(
    id: id,
    version: 'test',
    publishedAt: DateTime.utc(2026, 12, 9),
    downloadUri: uri,
    isDelta: delta,
    fullDownloadUri: Uri.parse(uri.toString().replaceFirst('delta', 'full')),
    deltaDownloadUri: Uri.parse(uri.toString().replaceFirst('full', 'delta')),
    sha256: sha256,
  );
}

FiasArchiveDownloader _downloader(
  Directory directory, {
  void Function(int, int?)? progress,
  FiasDownloadControl? control,
}) => FiasArchiveDownloader(
  catalog: _Catalog(),
  storageDirectory: directory,
  timeout: const Duration(seconds: 10),
  progress: progress,
  control: control,
  uriValidator: (uri) {
    if (uri.scheme != 'http' || uri.host != '127.0.0.1') {
      throw const FiasArchiveDownloadException('Test URI rejected.');
    }
  },
);

void main() {
  for (final delta in [false, true]) {
    test('возобновляет ${delta ? 'дельта' : 'полный'} архив после обрыва '
        'и использует готовый файл повторно', () async {
      final directory = await Directory.systemTemp.createTemp('fias_resume_');
      final bytes = await _zipBytes();
      final splitAt = bytes.length ~/ 2;
      final requests = <String?>[];
      final ifRanges = <String?>[];
      var requestCount = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requestCount++;
        final range = request.headers.value(HttpHeaders.rangeHeader);
        requests.add(range);
        ifRanges.add(request.headers.value(HttpHeaders.ifRangeHeader));
        final response = request.response;
        response.headers.set(HttpHeaders.etagHeader, '"release-v1"');

        if (requestCount == 1) {
          response.bufferOutput = false;
          response.contentLength = bytes.length;
          response.add(bytes.sublist(0, splitAt));
          await response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          try {
            response.add(bytes.sublist(splitAt));
            await response.close();
          } catch (_) {
            // Клиент намеренно прервал соединение после первой порции.
          }
          return;
        }

        final match = RegExp(r'^bytes=(\d+)-$').firstMatch(range ?? '');
        if (match == null) {
          response.statusCode = HttpStatus.badRequest;
          await response.close();
          return;
        }
        final offset = int.parse(match.group(1)!);
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $offset-${bytes.length - 1}/${bytes.length}',
        );
        response.contentLength = bytes.length - offset;
        response.add(bytes.sublist(offset));
        await response.close();
      });

      try {
        final uri = Uri.parse(
          'http://127.0.0.1:${server.port}/${delta ? 'delta' : 'full'}.zip',
        );
        final release = _release(
          id: delta ? 'delta-42' : 'full-42',
          uri: uri,
          delta: delta,
          sha256: sha256.convert(bytes).toString(),
        );
        final selected = delta
            ? release.forDeltaDownload()
            : release.forFullDownload();

        var interruptionInjected = false;
        await expectLater(
          _downloader(
            directory,
            progress: (received, total) {
              if (received > 0 && !interruptionInjected) {
                interruptionInjected = true;
                throw const SocketException('Искусственный обрыв соединения');
              }
            },
          ).download(selected),
          throwsA(isA<FiasArchiveDownloadException>()),
        );
        expect(interruptionInjected, isTrue);

        final partials = await FiasArchiveDownloader.findPartialDownloads(
          directory,
        );
        final partial = partials[selected.id];
        expect(partial, isNotNull);
        expect(partial!.receivedBytes, greaterThan(0));
        expect(partial.receivedBytes, lessThan(bytes.length));
        expect(partial.totalBytes, bytes.length);
        expect(partial.canResume, isTrue);
        expect(partial.remainingBytes, bytes.length - partial.receivedBytes);

        final progress = <(int, int?)>[];
        final resumedDownloader = FiasArchiveDownloader(
          catalog: _Catalog(),
          storageDirectory: directory,
          timeout: const Duration(seconds: 10),
          uriValidator: (uri) {
            if (uri.host != '127.0.0.1') {
              throw const FiasArchiveDownloadException('Test URI rejected.');
            }
          },
          progress: (received, total) => progress.add((received, total)),
        );
        final package = await resumedDownloader.download(selected);

        expect(requests, hasLength(2));
        expect(requests.last, 'bytes=${partial.receivedBytes}-');
        expect(ifRanges, [null, '"release-v1"']);
        expect(await File(package.filePath).readAsBytes(), bytes);
        expect(package.sha256, sha256.convert(bytes).toString());
        expect(progress.first.$1, partial.receivedBytes);
        expect(progress.last.$2, bytes.length);
        expect(
          await FiasArchiveDownloader.findPartialDownloads(directory),
          isEmpty,
        );

        final beforeCacheHit = requestCount;
        final cached = await _downloader(directory).download(selected);
        expect(cached.filePath, package.filePath);
        expect(requestCount, beforeCacheHit);
      } finally {
        await server.close(force: true);
        await directory.delete(recursive: true);
      }
    });
  }

  test('перезапускает загрузку с нуля, если сервер игнорирует Range', () async {
    final directory = await Directory.systemTemp.createTemp('fias_no_range_');
    final bytes = await _zipBytes();
    var requestCount = 0;
    final requests = <String?>[];
    final ifRanges = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requestCount++;
      requests.add(request.headers.value(HttpHeaders.rangeHeader));
      ifRanges.add(request.headers.value(HttpHeaders.ifRangeHeader));
      final response = request.response;
      response.headers.set(
        HttpHeaders.etagHeader,
        requestCount == 1 ? '"same-file"' : '"changed-file"',
      );
      response.contentLength = bytes.length;
      if (requestCount == 1) {
        response.bufferOutput = false;
        response.add(bytes.sublist(0, bytes.length ~/ 2));
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        try {
          response.add(bytes.sublist(bytes.length ~/ 2));
          await response.close();
        } catch (_) {}
      } else {
        response.statusCode = HttpStatus.ok;
        response.add(bytes);
        await response.close();
      }
    });

    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/full.zip');
      final release = _release(
        id: 'no-range-1',
        uri: uri,
        delta: false,
        sha256: sha256.convert(bytes).toString(),
      );
      var interruptionInjected = false;
      await expectLater(
        _downloader(
          directory,
          progress: (received, total) {
            if (received > 0 && !interruptionInjected) {
              interruptionInjected = true;
              throw const SocketException('Искусственный обрыв соединения');
            }
          },
        ).download(release),
        throwsA(isA<FiasArchiveDownloadException>()),
      );
      expect(interruptionInjected, isTrue);
      final package = await _downloader(directory).download(release);
      expect(requests, [null, startsWith('bytes=')]);
      expect(ifRanges, [null, '"same-file"']);
      expect(requestCount, 2);
      expect(await File(package.filePath).readAsBytes(), bytes);
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });


  test('пауза сохраняет частичный архив для последующего продолжения', () async {
    final directory = await Directory.systemTemp.createTemp('fias_pause_');
    final bytes = await _zipBytes();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requestCount = 0;
    final ranges = <String?>[];
    server.listen((request) async {
      requestCount++;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      request.response.headers.set(HttpHeaders.etagHeader, '"pause-v1"');
      if (requestCount == 1) {
        request.response.bufferOutput = false;
        request.response.contentLength = bytes.length;
        request.response.add(bytes.sublist(0, bytes.length ~/ 2));
        await request.response.flush();
        await Future<void>.delayed(const Duration(seconds: 1));
        try {
          request.response.add(bytes.sublist(bytes.length ~/ 2));
          await request.response.close();
        } catch (_) {}
      } else {
        final match = RegExp(r'^bytes=(\d+)-$').firstMatch(range ?? '');
        final offset = int.parse(match!.group(1)!);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $offset-\${bytes.length - 1}/\${bytes.length}',
        );
        request.response.contentLength = bytes.length - offset;
        request.response.add(bytes.sublist(offset));
        await request.response.close();
      }
    });
    try {
      final uri = Uri.parse('http://127.0.0.1:\${server.port}/full.zip');
      final release = _release(
        id: 'pause-1',
        uri: uri,
        delta: false,
        sha256: sha256.convert(bytes).toString(),
      );
      final control = FiasDownloadControl();
      await expectLater(
        _downloader(
          directory,
          control: control,
          progress: (received, total) {
            if (received > 0) control.pause();
          },
        ).download(release),
        throwsA(isA<FiasDownloadPausedException>()),
      );
      final partials = await FiasArchiveDownloader.findPartialDownloads(
        directory,
      );
      expect(partials['pause-1'], isNotNull);
      expect(partials['pause-1']!.receivedBytes, greaterThan(0));
      expect(
        await File('\${directory.path}/pause-1.zip.part.json').exists(),
        isTrue,
      );

      final resumed = await _downloader(directory).download(release);
      expect(requestCount, 2);
      expect(ranges.first, isNull);
      expect(ranges.last, 'bytes=\${partials['pause-1']!.receivedBytes}-');
      expect(await File(resumed.filePath).readAsBytes(), bytes);
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });

  test('отмена удаляет частичный архив и его метаданные', () async {
    final directory = await Directory.systemTemp.createTemp('fias_cancel_');
    final bytes = await _zipBytes();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.bufferOutput = false;
      request.response.headers.set(HttpHeaders.etagHeader, '"cancel-v1"');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });
    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/full.zip');
      final release = _release(
        id: 'cancel-1',
        uri: uri,
        delta: false,
        sha256: sha256.convert(bytes).toString(),
      );
      final control = FiasDownloadControl();
      await expectLater(
        _downloader(
          directory,
          control: control,
          progress: (received, total) {
            if (received > 0) control.cancel();
          },
        ).download(release),
        throwsA(isA<FiasDownloadCancelledException>()),
      );
      expect(
        await File('${directory.path}/cancel-1.zip.part').exists(),
        isFalse,
      );
      expect(
        await File('${directory.path}/cancel-1.zip.part.json').exists(),
        isFalse,
      );
      expect(
        await FiasArchiveDownloader.findPartialDownloads(directory),
        isEmpty,
      );
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });

  test('отклоняет архив с повреждённой структурой ZIP', () async {
    final directory = await Directory.systemTemp.createTemp('fias_bad_zip_');
    final invalidBytes = [1, 2, 3, 4, 5, 6, 7, 8];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.contentLength = invalidBytes.length;
      request.response.add(invalidBytes);
      await request.response.close();
    });

    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/broken.zip');
      final release = _release(
        id: 'broken-1',
        uri: uri,
        delta: false,
        sha256: sha256.convert(invalidBytes).toString(),
      );
      await expectLater(
        _downloader(directory).download(release),
        throwsA(
          isA<FiasArchiveDownloadException>().having(
            (error) => error.message,
            'message',
            contains('ZIP-архив повреждён'),
          ),
        ),
      );
      expect(
        await File('${directory.path}/broken-1.zip.part').exists(),
        isFalse,
      );
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });
  test('отклоняет архив с несовпадающей SHA-256', () async {
    final directory = await Directory.systemTemp.createTemp('fias_bad_sha_');
    final bytes = await _zipBytes();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });

    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/wrong-sha.zip');
      final release = _release(
        id: 'wrong-sha-1',
        uri: uri,
        delta: false,
        sha256: List<String>.filled(64, '0').join(),
      );
      await expectLater(
        _downloader(directory).download(release),
        throwsA(
          isA<FiasArchiveDownloadException>().having(
            (error) => error.message,
            'message',
            contains('SHA-256'),
          ),
        ),
      );
      expect(
        await File('${directory.path}/wrong-sha-1.zip.part').exists(),
        isFalse,
      );
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });
}
).firstMatch(range ?? '');
        final offset = int.parse(match!.group(1)!);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $offset-${bytes.length - 1}/${bytes.length}',
        );
        request.response.contentLength = bytes.length - offset;
        request.response.add(bytes.sublist(offset));
        await request.response.close();
      }
    });
    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/full.zip');
      final release = _release(
        id: 'pause-1',
        uri: uri,
        delta: false,
        sha256: sha256.convert(bytes).toString(),
      );
      final control = FiasDownloadControl();
      await expectLater(
        _downloader(
          directory,
          control: control,
          progress: (received, total) {
            if (received > 0) control.pause();
          },
        ).download(release),
        throwsA(isA<FiasDownloadPausedException>()),
      );
      final partials = await FiasArchiveDownloader.findPartialDownloads(
        directory,
      );
      expect(partials['pause-1'], isNotNull);
      expect(partials['pause-1']!.receivedBytes, greaterThan(0));
      expect(
        await File('${directory.path}/pause-1.zip.part.json').exists(),
        isTrue,
      );
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });

  test('отмена удаляет частичный архив и его метаданные', () async {
    final directory = await Directory.systemTemp.createTemp('fias_cancel_');
    final bytes = await _zipBytes();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.bufferOutput = false;
      request.response.headers.set(HttpHeaders.etagHeader, '"cancel-v1"');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });
    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/full.zip');
      final release = _release(
        id: 'cancel-1',
        uri: uri,
        delta: false,
        sha256: sha256.convert(bytes).toString(),
      );
      final control = FiasDownloadControl();
      await expectLater(
        _downloader(
          directory,
          control: control,
          progress: (received, total) {
            if (received > 0) control.cancel();
          },
        ).download(release),
        throwsA(isA<FiasDownloadCancelledException>()),
      );
      expect(
        await File('${directory.path}/cancel-1.zip.part').exists(),
        isFalse,
      );
      expect(
        await File('${directory.path}/cancel-1.zip.part.json').exists(),
        isFalse,
      );
      expect(
        await FiasArchiveDownloader.findPartialDownloads(directory),
        isEmpty,
      );
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });

  test('отклоняет архив с повреждённой структурой ZIP', () async {
    final directory = await Directory.systemTemp.createTemp('fias_bad_zip_');
    final invalidBytes = [1, 2, 3, 4, 5, 6, 7, 8];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.contentLength = invalidBytes.length;
      request.response.add(invalidBytes);
      await request.response.close();
    });

    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/broken.zip');
      final release = _release(
        id: 'broken-1',
        uri: uri,
        delta: false,
        sha256: sha256.convert(invalidBytes).toString(),
      );
      await expectLater(
        _downloader(directory).download(release),
        throwsA(
          isA<FiasArchiveDownloadException>().having(
            (error) => error.message,
            'message',
            contains('ZIP-архив повреждён'),
          ),
        ),
      );
      expect(
        await File('${directory.path}/broken-1.zip.part').exists(),
        isFalse,
      );
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });
  test('отклоняет архив с несовпадающей SHA-256', () async {
    final directory = await Directory.systemTemp.createTemp('fias_bad_sha_');
    final bytes = await _zipBytes();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });

    try {
      final uri = Uri.parse('http://127.0.0.1:${server.port}/wrong-sha.zip');
      final release = _release(
        id: 'wrong-sha-1',
        uri: uri,
        delta: false,
        sha256: List<String>.filled(64, '0').join(),
      );
      await expectLater(
        _downloader(directory).download(release),
        throwsA(
          isA<FiasArchiveDownloadException>().having(
            (error) => error.message,
            'message',
            contains('SHA-256'),
          ),
        ),
      );
      expect(
        await File('${directory.path}/wrong-sha-1.zip.part').exists(),
        isFalse,
      );
    } finally {
      await server.close(force: true);
      await directory.delete(recursive: true);
    }
  });
}
