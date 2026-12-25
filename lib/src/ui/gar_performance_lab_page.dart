import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:xml/xml_events.dart';

/// Изолированный стенд измерения обработки регионального набора ГАР.
class GarPerformanceLabPage extends StatefulWidget {
  const GarPerformanceLabPage({super.key});
  @override
  State<GarPerformanceLabPage> createState() => _GarPerformanceLabPageState();
}

class _GarPerformanceLabPageState extends State<GarPerformanceLabPage> {
  final _zip = TextEditingController();
  String? _root, _region, _logPath;
  final _xmlFiles = <String>[];
  final _log = <String>[];
  bool _busy = false;
  String _status = 'Укажите путь к полному ZIP-архиву ГАР.';
  int _peakRss = 0;
  Timer? _sampler;
  IOSink? _sink;

  Directory get _dir => Directory(_root!);
  Directory get _regionDir => Directory(p.join(_root!, 'region', _region!));
  Directory get _jsonDir => Directory(p.join(_root!, 'jsonl'));
  Directory get _binDir => Directory(p.join(_root!, 'binary'));
  Directory get _dbDir => Directory(p.join(_root!, 'sqlite'));

  @override
  void dispose() {
    _sampler?.cancel();
    _sink?.close();
    _zip.dispose();
    super.dispose();
  }

  Future<void> _logEvent(String event, Map<String, Object?> data) async {
    final line = jsonEncode({
      'timeUtc': DateTime.now().toUtc().toIso8601String(),
      'event': event,
      ...data,
    });
    _log.add(line);
    _sink?.writeln(line);
    await _sink?.flush();
    if (mounted) setState(() {});
  }

  Future<void> _init() async {
    final path = _zip.text.trim().replaceAll('"', '');
    final file = File(path);
    if (!await file.exists()) throw StateError('ZIP не найден: ' + path);
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    _root = p.join(file.parent.path, 'medialog_fias_benchmark_' + stamp);
    await _dir.create(recursive: true);
    _logPath = p.join(_root!, 'benchmark.jsonl');
    _sink = File(_logPath!).openWrite();
    await _logEvent('benchmark_started', {
      'zipPath': file.path,
      'zipBytes': await file.length(),
      'workspace': _root,
      'platform': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'processorCount': Platform.numberOfProcessors,
      'dartVersion': Platform.version,
    });
  }

  Future<double?> _cpuSeconds() async {
    if (!Platform.isWindows) return null;
    try {
      final result = await Process.run('powershell.exe', [
        '-NoProfile', '-NonInteractive', '-Command',
        '(Get-Process -Id ' + pid.toString() + ').CPU'
      ]);
      if (result.exitCode != 0) return null;
      return double.tryParse(result.stdout.toString().trim());
    } catch (_) {
      return null;
    }
  }

  Future<T> _measure<T>(String name, Future<T> Function() task) async {
    final cpu0 = await _cpuSeconds();
    final sw = Stopwatch()..start();
    final started = DateTime.now().toUtc().toIso8601String();
    final rss0 = ProcessInfo.currentRss;
    _peakRss = rss0;
    _sampler?.cancel();
    _sampler = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final rss = ProcessInfo.currentRss;
      if (rss > _peakRss) _peakRss = rss;
    });
    await _logEvent('step_started', {'step': name, 'rssBeforeBytes': rss0});
    try {
      final result = await task();
      sw.stop();
      _sampler?.cancel();
      final rss1 = ProcessInfo.currentRss;
      final cpu1 = await _cpuSeconds();
      final cpuDelta = cpu0 == null || cpu1 == null ? null : cpu1 - cpu0;
      final cpuPercent = cpuDelta == null || sw.elapsedMicroseconds == 0
          ? null
          : cpuDelta / (sw.elapsedMicroseconds / 1000000) /
              Platform.numberOfProcessors * 100;
      await _logEvent('step_completed', {
        'step': name,
        'startedAtUtc': started,
        'elapsedUs': sw.elapsedMicroseconds,
        'elapsedMs': sw.elapsedMilliseconds,
        'rssBeforeBytes': rss0,
        'rssAfterBytes': rss1,
        'peakSampledRssBytes': _peakRss,
        'peakGrowthBytes': (_peakRss - rss0).clamp(0, 1 << 62),
        'processCpuSeconds': cpuDelta,
        'averageProcessCpuPercentOfMachine': cpuPercent,
      });
      return result;
    } catch (e, st) {
      sw.stop();
      _sampler?.cancel();
      await _logEvent('step_failed', {
        'step': name,
        'elapsedUs': sw.elapsedMicroseconds,
        'error': e.toString(),
        'stack': st.toString(),
        'peakSampledRssBytes': _peakRss,
      });
      rethrow;
    }
  }

  Future<void> _run(String title, Future<void> Function() task) async {
    if (_busy) return;
    setState(() { _busy = true; _status = title + '...'; });
    try {
      if (_root == null) await _init();
      await task();
      if (mounted) setState(() => _status = title + ': завершено.');
    } catch (e) {
      if (mounted) setState(() => _status = 'Ошибка: ' + e.toString());
      await _logEvent('operation_failed', {'operation': title, 'error': e.toString()});
    } finally {
      _sampler?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _extract() => _run('Распаковка первого региона', () async {
    final zip = File(_zip.text.trim().replaceAll('"', ''));
    await _measure('extract_first_region', () async {
      final input = InputFileStream(zip.path);
      try {
        final archive = ZipDecoder().decodeStream(input, verify: true);
        final regions = <String>{};
        for (final e in archive) {
          if (!e.isFile) continue;
          final parts = e.name.replaceAll(r'\', '/').split('/').where((x) => x.isNotEmpty).toList();
          final regionIndex = parts.indexWhere((x) => RegExp(r'^\d{2}
        }
        final sorted = regions.toList()..sort();
        if (sorted.isEmpty) throw StateError('Региональные каталоги 01, 02... не найдены.');
        _region = sorted.first;
        await _regionDir.create(recursive: true);
        var count = 0, bytes = 0, xmlBytes = 0;
        final manifest = <Map<String, Object?>>[];
        for (final e in archive) {
          if (!e.isFile) continue;
          final parts = e.name.replaceAll(r'\', '/').split('/').where((x) => x.isNotEmpty).toList();
          final regionIndex = parts.indexWhere((x) => x == _region);
          if (regionIndex < 0 || regionIndex >= parts.length - 1) continue;
          if (e.isSymbolicLink || parts.any((x) => x == '..' || x == '.')) throw StateError('Небезопасный путь: ' + e.name);
          final relative = p.joinAll(parts.skip(regionIndex + 1));
          final outPath = p.normalize(p.join(_regionDir.path, relative));
          if (!p.isWithin(_regionDir.path, outPath)) throw StateError('Путь вне региона: ' + e.name);
          final outFile = File(outPath);
          await outFile.parent.create(recursive: true);
          final output = OutputFileStream(outFile.path);
          try { e.writeContent(output); } finally { output.closeSync(); }
          final size = await outFile.length();
          final isXml = p.extension(outPath).toLowerCase() == '.xml';
          count++; bytes += size;
          if (isXml) { xmlBytes += size; _xmlFiles.add(outPath); }
          manifest.add({'archivePath': e.name, 'file': relative, 'bytes': size, 'xml': isXml});
        }
        _xmlFiles.sort();
        if (_xmlFiles.isEmpty) throw StateError('В регионе ' + _region! + ' нет XML.');
        await _logEvent('region_extracted', {
          'region': _region, 'regionCandidates': sorted,
          'archiveBytes': await zip.length(), 'extractedFiles': count,
          'extractedBytes': bytes, 'xmlFiles': _xmlFiles.length,
          'xmlBytes': xmlBytes, 'fileManifest': manifest,
        });
        if (mounted) setState(() {});
      } finally { input.closeSync(); }
    });
  });

  void _binaryHeader(IOSink sink, List<String> keys) {
    sink.add(ascii.encode('FIASB001'));
    final count = ByteData(2)..setUint16(0, keys.length, Endian.little);
    sink.add(count.buffer.asUint8List());
    for (final key in keys) {
      final b = utf8.encode(key);
      final n = ByteData(2)..setUint16(0, b.length, Endian.little);
      sink.add(n.buffer.asUint8List()); sink.add(b);
    }
  }

  void _binaryRow(IOSink sink, List<String> keys, Map<String, String> attrs) {
    for (final key in keys) {
      final value = attrs[key];
      final b = value == null ? null : utf8.encode(value);
      final n = ByteData(4)..setInt32(0, b?.length ?? -1, Endian.little);
      sink.add(n.buffer.asUint8List());
      if (b != null) sink.add(b);
    }
  }

  Future<int> _convert({required bool binary}) async {
    final outDir = binary ? _binDir : _jsonDir;
    await outDir.create(recursive: true);
    var allRows = 0, allBytes = 0;
    for (final source in _xmlFiles) {
      final rel = p.relative(source, from: _regionDir.path);
      final outputPath = p.join(outDir.path, rel + (binary ? '.fiasb' : '.jsonl'));
      await File(outputPath).parent.create(recursive: true);
      final sink = File(outputPath).openWrite();
      var depth = 0, rows = 0;
      var rootName = '', recordName = '';
      List<String>? keys;
      try {
        await for (final batch in File(source).openRead().transform(utf8.decoder)
            .toXmlEvents(validateDocument: true, validateNesting: true)) {
          for (final event in batch) {
            if (event is XmlStartElementEvent) {
              if (depth == 0) rootName = event.localName;
              if (depth == 1) {
                recordName = recordName.isEmpty ? event.localName : recordName;
                if (recordName != event.localName) throw FormatException('Разные типы записей в ' + source);
                final attrs = <String, String>{for (final a in event.attributes) a.localName: a.value};
                if (binary) {
                  keys ??= (attrs.keys.toList()..sort());
                  if (attrs.keys.any((k) => !keys!.contains(k))) throw FormatException('Изменился набор атрибутов в ' + source);
                  if (rows == 0) _binaryHeader(sink, keys!);
                  _binaryRow(sink, keys!, attrs);
                } else {
                  sink.writeln(jsonEncode(attrs));
                }
                rows++;
              }
              if (!event.isSelfClosing) depth++;
            } else if (event is XmlEndElementEvent) { depth--; }
          }
        }
        if (binary && keys == null) _binaryHeader(sink, const []);
        await sink.flush();
      } finally { await sink.close(); }
      final size = await File(outputPath).length();
      allRows += rows; allBytes += size;
      await _logEvent(binary ? 'xml_to_binary_file' : 'xml_to_jsonl_file', {
        'sourceXml': source, 'sourceXmlBytes': await File(source).length(),
        'outputFile': outputPath, 'outputBytes': size, 'records': rows,
        'rootElement': rootName, 'recordElement': recordName,
        'bytesPerRecord': rows == 0 ? 0 : size / rows,
      });
    }
    await _logEvent(binary ? 'xml_to_binary_summary' : 'xml_to_jsonl_summary', {
      'region': _region, 'files': _xmlFiles.length, 'records': allRows, 'outputBytes': allBytes,
    });
    return allRows;
  }

  Future<void> _convertAction(bool binary) => _run(binary ? 'XML → бинарный формат' : 'XML → JSONL', () async {
    if (_xmlFiles.isEmpty) throw StateError('Сначала распакуйте регион.');
    await _measure(binary ? 'xml_to_binary' : 'xml_to_jsonl', () async => _convert(binary: binary));
  });

  Future<void> _sqliteImport(bool binary) => _run(binary ? 'Бинарный формат → SQLite' : 'JSONL → SQLite', () async {
    final sourceDir = binary ? _binDir : _jsonDir;
    final ext = binary ? '.fiasb' : '.jsonl';
    final files = <File>[];
    if (await sourceDir.exists()) {
      await for (final entity in sourceDir.list(recursive: true)) {
        if (entity is File && entity.path.endsWith(ext)) files.add(entity);
      }
    }
    files.sort((a,b) => a.path.compareTo(b.path));
    if (files.isEmpty) throw StateError('Нет входных файлов ' + ext);
    await _dbDir.create(recursive: true);
    final dbFile = File(p.join(_dbDir.path, binary ? 'binary.sqlite' : 'jsonl.sqlite'));
    if (await dbFile.exists()) await dbFile.delete();
    await _measure(binary ? 'binary_to_sqlite' : 'jsonl_to_sqlite', () async {
      final db = sqlite3.open(dbFile.path);
      try {
        db.execute('PRAGMA journal_mode=OFF');
        db.execute('PRAGMA synchronous=OFF');
        db.execute('CREATE TABLE records(source_file TEXT, row_number INTEGER, attributes_json TEXT)');
        final insert = db.prepare('INSERT INTO records VALUES (?, ?, ?)');
        var total = 0, pending = 0;
        db.execute('BEGIN');
        try {
          for (final file in files) {
            var row = 0;
            if (binary) {
              final reader = await _BinaryReader.open(file);
              try {
                while (true) {
                  final attrs = await reader.next();
                  if (attrs == null) break;
                  row++; total++; pending++;
                  insert.execute([p.basename(file.path), row, jsonEncode(attrs)]);
                  if (pending >= 2000) { db.execute('COMMIT'); db.execute('BEGIN'); pending = 0; }
                }
              } finally { await reader.close(); }
            } else {
              await for (final line in file.openRead().transform(utf8.decoder).transform(const LineSplitter())) {
                if (line.isEmpty) continue;
                final value = jsonDecode(line);
                if (value is! Map<String, dynamic>) throw FormatException('Некорректная JSONL строка');
                row++; total++; pending++;
                insert.execute([p.basename(file.path), row, line]);
                if (pending >= 2000) { db.execute('COMMIT'); db.execute('BEGIN'); pending = 0; }
              }
            }
          }
          db.execute('COMMIT');
        } catch (_) { db.execute('ROLLBACK'); rethrow; }
        finally { insert.dispose(); }
        final actual = db.select('SELECT COUNT(*) AS n FROM records').first['n'] as int;
        if (actual != total) throw StateError('Потеря строк SQLite: ' + actual.toString() + '/' + total.toString());
        await _logEvent(binary ? 'binary_sqlite_summary' : 'jsonl_sqlite_summary', {
          'database': dbFile.path, 'databaseBytes': await dbFile.length(),
          'records': actual, 'sourceFiles': files.length, 'transactionBatch': 2000,
          'journalMode': 'OFF', 'synchronous': 'OFF',
        });
      } finally { db.dispose(); }
    });
  });

  String _bytes(int n) {
    var v = n.toDouble(); var i = 0;
    const u = ['Б','КБ','МБ','ГБ','ТБ'];
    while (v >= 1024 && i < u.length - 1) { v /= 1024; i++; }
    return v.toStringAsFixed(2) + ' ' + u[i];
  }

  Widget _button(String title, String detail, IconData icon, VoidCallback? action) => Card(
    child: ListTile(
      leading: Icon(icon), title: Text(title), subtitle: Text(detail),
      trailing: FilledButton(onPressed: _busy ? null : action, child: const Text('Запустить')),
    ),
  );

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text('Лаборатория производительности ГАР', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text('Тесты выполняются на первом региональном каталоге. SQL Server и рабочие таблицы Medialog не используются. Результаты сохраняются рядом с ZIP.'),
      const SizedBox(height: 12),
      TextField(controller: _zip, onChanged: (_) => setState(() {}), decoration: const InputDecoration(
        labelText: 'Полный путь к скачанному ZIP-архиву', hintText: r'F:\FIAS\gar_full.zip',
        border: OutlineInputBorder(),
      )),
      if (_root != null) SelectableText('Рабочий каталог: ' + _root!),
      if (_logPath != null) SelectableText('Журнал: ' + _logPath!),
      if (_region != null) Text('Регион: ' + _region! + ' · XML: ' + _xmlFiles.length.toString()),
      const SizedBox(height: 10),
      _button('1. Распаковать первый регион', 'Извлечь только первый региональный каталог из ZIP.', Icons.folder_zip_outlined, _zip.text.trim().isEmpty ? null : _extract),
      _button('2. XML → JSONL', 'Потоковый XML-разбор и запись атрибутов в JSON Lines.', Icons.data_object, _xmlFiles.isEmpty ? null : () => _convertAction(false)),
      _button('3. XML → бинарный формат', 'Словарь имён атрибутов и бинарные значения с длинами.', Icons.memory, _xmlFiles.isEmpty ? null : () => _convertAction(true)),
      _button('4. JSONL → SQLite', 'Отдельная SQLite, одинаковые настройки транзакций.', Icons.table_chart_outlined, _root != null && _jsonDir.existsSync() ? () => _sqliteImport(false) : null),
      _button('5. Бинарный формат → SQLite', 'Отдельная SQLite с тем же набором строк.', Icons.storage_outlined, _root != null && _binDir.existsSync() ? () => _sqliteImport(true) : null),
      if (_busy) const LinearProgressIndicator(),
      Text(_status),
      const SizedBox(height: 8),
      Text('RAM процесса сейчас: ' + _bytes(ProcessInfo.currentRss) + ' · максимум выборки: ' + _bytes(_peakRss)),
      Text('Событий журнала: ' + _log.length.toString()),
      Container(
        constraints: const BoxConstraints(maxHeight: 280),
        padding: const EdgeInsets.all(8),
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: SelectableText(_log.reversed.take(40).toList().reversed.join('\n'),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
      ),
    ],
  );
}

class _BinaryReader {
  _BinaryReader(this.file);
  final RandomAccessFile file;
  late final List<String> keys;

  static Future<_BinaryReader> open(File input) async {
    final r = _BinaryReader(await input.open());
    final magic = await r.file.read(8);
    if (ascii.decode(magic) != 'FIASB001') throw const FormatException('Неверная сигнатура FIASB');
    final n = await r.file.read(2);
    if (n.length != 2) throw const FormatException('Обрезан заголовок FIASB');
    final count = ByteData.sublistView(Uint8List.fromList(n)).getUint16(0, Endian.little);
    final fields = <String>[];
    for (var i=0; i<count; i++) {
      final lb = await r.file.read(2);
      if (lb.length != 2) throw const FormatException('Обрезан словарь FIASB');
      final len = ByteData.sublistView(Uint8List.fromList(lb)).getUint16(0, Endian.little);
      final b = await r.file.read(len);
      if (b.length != len) throw const FormatException('Обрезано имя поля FIASB');
      fields.add(utf8.decode(b));
    }
    r.keys = fields;
    return r;
  }

  Future<Map<String,String>?> next() async {
    if (await file.position() >= await file.length()) return null;
    final row = <String,String>{};
    for (final key in keys) {
      final lb = await file.read(4);
      if (lb.length != 4) throw const FormatException('Обрезана запись FIASB');
      final len = ByteData.sublistView(Uint8List.fromList(lb)).getInt32(0, Endian.little);
      if (len == -1) continue;
      if (len < 0 || len > 64*1024*1024) throw FormatException('Некорректная длина поля: ' + len.toString());
      final b = await file.read(len);
      if (b.length != len) throw const FormatException('Обрезано значение FIASB');
      row[key] = utf8.decode(b);
    }
    return row;
  }

  Future<void> close() => file.close();
}
).hasMatch(x));
          if (regionIndex >= 0 && regionIndex < parts.length - 1) regions.add(parts[regionIndex]);
        }
        final sorted = regions.toList()..sort();
        if (sorted.isEmpty) throw StateError('Региональные каталоги 01, 02... не найдены.');
        _region = sorted.first;
        await _regionDir.create(recursive: true);
        var count = 0, bytes = 0, xmlBytes = 0;
        final manifest = <Map<String, Object?>>[];
        for (final e in archive) {
          if (!e.isFile) continue;
          final parts = e.name.replaceAll(r'\', '/').split('/').where((x) => x.isNotEmpty).toList();
          if (parts.length < 2 || parts.first != _region) continue;
          if (e.isSymbolicLink || parts.any((x) => x == '..' || x == '.')) throw StateError('Небезопасный путь: ' + e.name);
          final relative = p.joinAll(parts.skip(1));
          final outPath = p.normalize(p.join(_regionDir.path, relative));
          if (!p.isWithin(_regionDir.path, outPath)) throw StateError('Путь вне региона: ' + e.name);
          final outFile = File(outPath);
          await outFile.parent.create(recursive: true);
          final output = OutputFileStream(outFile.path);
          try { e.writeContent(output); } finally { output.closeSync(); }
          final size = await outFile.length();
          final isXml = p.extension(outPath).toLowerCase() == '.xml';
          count++; bytes += size;
          if (isXml) { xmlBytes += size; _xmlFiles.add(outPath); }
          manifest.add({'archivePath': e.name, 'file': relative, 'bytes': size, 'xml': isXml});
        }
        _xmlFiles.sort();
        if (_xmlFiles.isEmpty) throw StateError('В регионе ' + _region! + ' нет XML.');
        await _logEvent('region_extracted', {
          'region': _region, 'regionCandidates': sorted,
          'archiveBytes': await zip.length(), 'extractedFiles': count,
          'extractedBytes': bytes, 'xmlFiles': _xmlFiles.length,
          'xmlBytes': xmlBytes, 'fileManifest': manifest,
        });
        if (mounted) setState(() {});
      } finally { input.closeSync(); }
    });
  });

  void _binaryHeader(IOSink sink, List<String> keys) {
    sink.add(ascii.encode('FIASB001'));
    final count = ByteData(2)..setUint16(0, keys.length, Endian.little);
    sink.add(count.buffer.asUint8List());
    for (final key in keys) {
      final b = utf8.encode(key);
      final n = ByteData(2)..setUint16(0, b.length, Endian.little);
      sink.add(n.buffer.asUint8List()); sink.add(b);
    }
  }

  void _binaryRow(IOSink sink, List<String> keys, Map<String, String> attrs) {
    for (final key in keys) {
      final value = attrs[key];
      final b = value == null ? null : utf8.encode(value);
      final n = ByteData(4)..setInt32(0, b?.length ?? -1, Endian.little);
      sink.add(n.buffer.asUint8List());
      if (b != null) sink.add(b);
    }
  }

  Future<int> _convert({required bool binary}) async {
    final outDir = binary ? _binDir : _jsonDir;
    await outDir.create(recursive: true);
    var allRows = 0, allBytes = 0;
    for (final source in _xmlFiles) {
      final rel = p.relative(source, from: _regionDir.path);
      final outputPath = p.join(outDir.path, rel + (binary ? '.fiasb' : '.jsonl'));
      await File(outputPath).parent.create(recursive: true);
      final sink = File(outputPath).openWrite();
      var depth = 0, rows = 0;
      var rootName = '', recordName = '';
      List<String>? keys;
      try {
        await for (final batch in File(source).openRead().transform(utf8.decoder)
            .toXmlEvents(validateDocument: true, validateNesting: true)) {
          for (final event in batch) {
            if (event is XmlStartElementEvent) {
              if (depth == 0) rootName = event.localName;
              if (depth == 1) {
                recordName = recordName.isEmpty ? event.localName : recordName;
                if (recordName != event.localName) throw FormatException('Разные типы записей в ' + source);
                final attrs = <String, String>{for (final a in event.attributes) a.localName: a.value};
                if (binary) {
                  keys ??= (attrs.keys.toList()..sort());
                  if (attrs.keys.any((k) => !keys!.contains(k))) throw FormatException('Изменился набор атрибутов в ' + source);
                  if (rows == 0) _binaryHeader(sink, keys!);
                  _binaryRow(sink, keys!, attrs);
                } else {
                  sink.writeln(jsonEncode(attrs));
                }
                rows++;
              }
              if (!event.isSelfClosing) depth++;
            } else if (event is XmlEndElementEvent) { depth--; }
          }
        }
        if (binary && keys == null) _binaryHeader(sink, const []);
        await sink.flush();
      } finally { await sink.close(); }
      final size = await File(outputPath).length();
      allRows += rows; allBytes += size;
      await _logEvent(binary ? 'xml_to_binary_file' : 'xml_to_jsonl_file', {
        'sourceXml': source, 'sourceXmlBytes': await File(source).length(),
        'outputFile': outputPath, 'outputBytes': size, 'records': rows,
        'rootElement': rootName, 'recordElement': recordName,
        'bytesPerRecord': rows == 0 ? 0 : size / rows,
      });
    }
    await _logEvent(binary ? 'xml_to_binary_summary' : 'xml_to_jsonl_summary', {
      'region': _region, 'files': _xmlFiles.length, 'records': allRows, 'outputBytes': allBytes,
    });
    return allRows;
  }

  Future<void> _convertAction(bool binary) => _run(binary ? 'XML → бинарный формат' : 'XML → JSONL', () async {
    if (_xmlFiles.isEmpty) throw StateError('Сначала распакуйте регион.');
    await _measure(binary ? 'xml_to_binary' : 'xml_to_jsonl', () async => _convert(binary: binary));
  });

  Future<void> _sqliteImport(bool binary) => _run(binary ? 'Бинарный формат → SQLite' : 'JSONL → SQLite', () async {
    final sourceDir = binary ? _binDir : _jsonDir;
    final ext = binary ? '.fiasb' : '.jsonl';
    final files = <File>[];
    if (await sourceDir.exists()) {
      await for (final entity in sourceDir.list(recursive: true)) {
        if (entity is File && entity.path.endsWith(ext)) files.add(entity);
      }
    }
    files.sort((a,b) => a.path.compareTo(b.path));
    if (files.isEmpty) throw StateError('Нет входных файлов ' + ext);
    await _dbDir.create(recursive: true);
    final dbFile = File(p.join(_dbDir.path, binary ? 'binary.sqlite' : 'jsonl.sqlite'));
    if (await dbFile.exists()) await dbFile.delete();
    await _measure(binary ? 'binary_to_sqlite' : 'jsonl_to_sqlite', () async {
      final db = sqlite3.open(dbFile.path);
      try {
        db.execute('PRAGMA journal_mode=OFF');
        db.execute('PRAGMA synchronous=OFF');
        db.execute('CREATE TABLE records(source_file TEXT, row_number INTEGER, attributes_json TEXT)');
        final insert = db.prepare('INSERT INTO records VALUES (?, ?, ?)');
        var total = 0, pending = 0;
        db.execute('BEGIN');
        try {
          for (final file in files) {
            var row = 0;
            if (binary) {
              final reader = await _BinaryReader.open(file);
              try {
                while (true) {
                  final attrs = await reader.next();
                  if (attrs == null) break;
                  row++; total++; pending++;
                  insert.execute([p.basename(file.path), row, jsonEncode(attrs)]);
                  if (pending >= 2000) { db.execute('COMMIT'); db.execute('BEGIN'); pending = 0; }
                }
              } finally { await reader.close(); }
            } else {
              await for (final line in file.openRead().transform(utf8.decoder).transform(const LineSplitter())) {
                if (line.isEmpty) continue;
                final value = jsonDecode(line);
                if (value is! Map<String, dynamic>) throw FormatException('Некорректная JSONL строка');
                row++; total++; pending++;
                insert.execute([p.basename(file.path), row, line]);
                if (pending >= 2000) { db.execute('COMMIT'); db.execute('BEGIN'); pending = 0; }
              }
            }
          }
          db.execute('COMMIT');
        } catch (_) { db.execute('ROLLBACK'); rethrow; }
        finally { insert.dispose(); }
        final actual = db.select('SELECT COUNT(*) AS n FROM records').first['n'] as int;
        if (actual != total) throw StateError('Потеря строк SQLite: ' + actual.toString() + '/' + total.toString());
        await _logEvent(binary ? 'binary_sqlite_summary' : 'jsonl_sqlite_summary', {
          'database': dbFile.path, 'databaseBytes': await dbFile.length(),
          'records': actual, 'sourceFiles': files.length, 'transactionBatch': 2000,
          'journalMode': 'OFF', 'synchronous': 'OFF',
        });
      } finally { db.dispose(); }
    });
  });

  String _bytes(int n) {
    var v = n.toDouble(); var i = 0;
    const u = ['Б','КБ','МБ','ГБ','ТБ'];
    while (v >= 1024 && i < u.length - 1) { v /= 1024; i++; }
    return v.toStringAsFixed(2) + ' ' + u[i];
  }

  Widget _button(String title, String detail, IconData icon, VoidCallback? action) => Card(
    child: ListTile(
      leading: Icon(icon), title: Text(title), subtitle: Text(detail),
      trailing: FilledButton(onPressed: _busy ? null : action, child: const Text('Запустить')),
    ),
  );

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text('Лаборатория производительности ГАР', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text('Тесты выполняются на первом региональном каталоге. SQL Server и рабочие таблицы Medialog не используются. Результаты сохраняются рядом с ZIP.'),
      const SizedBox(height: 12),
      TextField(controller: _zip, decoration: const InputDecoration(
        labelText: 'Полный путь к скачанному ZIP-архиву', hintText: r'F:\FIAS\gar_full.zip',
        border: OutlineInputBorder(),
      )),
      if (_root != null) SelectableText('Рабочий каталог: ' + _root!),
      if (_logPath != null) SelectableText('Журнал: ' + _logPath!),
      if (_region != null) Text('Регион: ' + _region! + ' · XML: ' + _xmlFiles.length.toString()),
      const SizedBox(height: 10),
      _button('1. Распаковать первый регион', 'Извлечь только первый региональный каталог из ZIP.', Icons.folder_zip_outlined, _zip.text.trim().isEmpty ? null : _extract),
      _button('2. XML → JSONL', 'Потоковый XML-разбор и запись атрибутов в JSON Lines.', Icons.data_object, _xmlFiles.isEmpty ? null : () => _convertAction(false)),
      _button('3. XML → бинарный формат', 'Словарь имён атрибутов и бинарные значения с длинами.', Icons.memory, _xmlFiles.isEmpty ? null : () => _convertAction(true)),
      _button('4. JSONL → SQLite', 'Отдельная SQLite, одинаковые настройки транзакций.', Icons.table_chart_outlined, _root != null && _jsonDir.existsSync() ? () => _sqliteImport(false) : null),
      _button('5. Бинарный формат → SQLite', 'Отдельная SQLite с тем же набором строк.', Icons.storage_outlined, _root != null && _binDir.existsSync() ? () => _sqliteImport(true) : null),
      if (_busy) const LinearProgressIndicator(),
      Text(_status),
      const SizedBox(height: 8),
      Text('RAM процесса сейчас: ' + _bytes(ProcessInfo.currentRss) + ' · максимум выборки: ' + _bytes(_peakRss)),
      Text('Событий журнала: ' + _log.length.toString()),
      Container(
        constraints: const BoxConstraints(maxHeight: 280),
        padding: const EdgeInsets.all(8),
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: SelectableText(_log.reversed.take(40).toList().reversed.join('\n'),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
      ),
    ],
  );
}

class _BinaryReader {
  _BinaryReader(this.file);
  final RandomAccessFile file;
  late final List<String> keys;

  static Future<_BinaryReader> open(File input) async {
    final r = _BinaryReader(await input.open());
    final magic = await r.file.read(8);
    if (ascii.decode(magic) != 'FIASB001') throw const FormatException('Неверная сигнатура FIASB');
    final n = await r.file.read(2);
    if (n.length != 2) throw const FormatException('Обрезан заголовок FIASB');
    final count = ByteData.sublistView(Uint8List.fromList(n)).getUint16(0, Endian.little);
    final fields = <String>[];
    for (var i=0; i<count; i++) {
      final lb = await r.file.read(2);
      if (lb.length != 2) throw const FormatException('Обрезан словарь FIASB');
      final len = ByteData.sublistView(Uint8List.fromList(lb)).getUint16(0, Endian.little);
      final b = await r.file.read(len);
      if (b.length != len) throw const FormatException('Обрезано имя поля FIASB');
      fields.add(utf8.decode(b));
    }
    r.keys = fields;
    return r;
  }

  Future<Map<String,String>?> next() async {
    if (await file.position() >= await file.length()) return null;
    final row = <String,String>{};
    for (final key in keys) {
      final lb = await file.read(4);
      if (lb.length != 4) throw const FormatException('Обрезана запись FIASB');
      final len = ByteData.sublistView(Uint8List.fromList(lb)).getInt32(0, Endian.little);
      if (len == -1) continue;
      if (len < 0 || len > 64*1024*1024) throw FormatException('Некорректная длина поля: ' + len.toString());
      final b = await file.read(len);
      if (b.length != len) throw const FormatException('Обрезано значение FIASB');
      row[key] = utf8.decode(b);
    }
    return row;
  }

  Future<void> close() => file.close();
}
