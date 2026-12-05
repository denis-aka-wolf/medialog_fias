import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  const response = '''
  {
    "VersionId": 20261204,
    "TextVersion": "БД ГАР от 04.12.2026",
    "GarXMLDeltaURL": "https://fias-file.nalog.ru/downloads/2026.12.04/gar_delta_xml.zip",
    "GarXMLFullURL": "https://fias-file.nalog.ru/downloads/2026.12.04/gar_xml.zip"
  }
  ''';

  test('разбирает выпуск и сохраняет обе ссылки на архивы', () async {
    final client = FiasReleaseCatalogClient(fetchJson: (_) async => response);

    final release = await client.findLatestRelease();

    expect(release, isNotNull);
    expect(release!.id, '20261204');
    expect(release.version, 'БД ГАР от 04.12.2026');
    expect(release.publishedAt, DateTime.utc(2026, 12, 4));
    expect(release.isDelta, isTrue);
    expect(release.downloadUri.path, contains('gar_delta_xml.zip'));
    expect(release.fullDownloadUri!.path, contains('gar_xml.zip'));
    expect(release.deltaDownloadUri!.path, contains('gar_delta_xml.zip'));
  });

  test('позволяет выбрать полную выгрузку для первой загрузки', () async {
    final client = FiasReleaseCatalogClient(fetchJson: (_) async => response);
    final release = (await client.findLatestRelease())!;

    final full = release.forFullDownload();

    expect(full.isDelta, isFalse);
    expect(full.downloadUri.path, contains('gar_xml.zip'));
  });

  test('не подменяет полную выгрузку дельтой при первой загрузке', () async {
    final client = FiasReleaseCatalogClient(
      fetchJson: (_) async => '''
        {
          "VersionId": 20261204,
          "TextVersion": "БД ГАР от 04.12.2026",
          "GarXMLDeltaURL": "https://fias-file.nalog.ru/gar_delta_xml.zip"
        }
      ''',
    );
    final release = (await client.findLatestRelease())!;

    expect(release.forFullDownload, throwsStateError);
  });

  test('использует полную выгрузку, если дельта-ссылка отсутствует', () async {
    final client = FiasReleaseCatalogClient(
      fetchJson: (_) async => '''
        {
          "VersionId": 20261204,
          "TextVersion": "БД ГАР от 04.12.2026",
          "GarXMLFullURL": "https://fias-file.nalog.ru/gar_xml.zip"
        }
      ''',
    );

    final release = await client.findLatestRelease();

    expect(release, isNotNull);
    expect(release!.isDelta, isFalse);
    expect(release.downloadUri.path, '/gar_xml.zip');
    expect(release.forDeltaDownload().isDelta, isFalse);
  });

  test('возвращает null, если каталог не содержит выпуска', () async {
    final client = FiasReleaseCatalogClient(fetchJson: (_) async => 'null');

    expect(await client.findLatestRelease(), isNull);
  });

  test('отклоняет ссылку на архив вне домена ФНС', () async {
    final client = FiasReleaseCatalogClient(
      fetchJson: (_) async => '''
        {
          "VersionId": 20261204,
          "TextVersion": "БД ГАР от 04.12.2026",
          "GarXMLDeltaURL": "https://example.com/gar_delta_xml.zip"
        }
      ''',
    );

    await expectLater(
      client.findLatestRelease(),
      throwsA(isA<FiasReleaseCatalogException>()),
    );
  });

  test('сообщает об ошибке при некорректном JSON', () async {
    final client = FiasReleaseCatalogClient(
      fetchJson: (_) async => '{not-json}',
    );

    await expectLater(
      client.findLatestRelease(),
      throwsA(isA<FiasReleaseCatalogException>()),
    );
  });

  test(
    'получает историю выпусков и сортирует её по числовому VersionId',
    () async {
      const history = '''
      [
        {
          "VersionId": 100,
          "TextVersion": "БД ГАР от 03.12.2026",
          "GarXMLDeltaURL": "https://fias-file.nalog.ru/delta/100.zip",
          "GarXMLFullURL": "https://fias-file.nalog.ru/full/100.zip"
        },
        {
          "VersionId": 9,
          "TextVersion": "БД ГАР от 02.12.2026",
          "GarXMLDeltaURL": "https://fias-file.nalog.ru/delta/9.zip",
          "GarXMLFullURL": "https://fias-file.nalog.ru/full/9.zip"
        }
      ]
    ''';
      final client = FiasReleaseCatalogClient(
        fetchJson: (uri) async => history,
      );

      final releases = await client.findReleaseHistory();

      expect(releases.map((release) => release.id), ['9', '100']);
      expect(releases.first.isDelta, isTrue);
      expect(releases.last.deltaDownloadUri!.path, '/delta/100.zip');
    },
  );

  test('возвращает пустую историю для пустого ответа', () async {
    final client = FiasReleaseCatalogClient(fetchJson: (_) async => 'null');

    expect(await client.findReleaseHistory(), isEmpty);
  });

  test('отклоняет историю с повторяющимися VersionId', () async {
    final client = FiasReleaseCatalogClient(
      fetchJson: (_) async => '''
        [
          {
            "VersionId": 10,
            "TextVersion": "БД ГАР от 02.12.2026",
            "GarXMLDeltaURL": "https://fias-file.nalog.ru/delta/10.zip"
          },
          {
            "VersionId": 10,
            "TextVersion": "БД ГАР от 03.12.2026",
            "GarXMLDeltaURL": "https://fias-file.nalog.ru/delta/10b.zip"
          }
        ]
      ''',
    );

    await expectLater(
      client.findReleaseHistory(),
      throwsA(isA<FiasReleaseCatalogException>()),
    );
  });

  test('отклоняет нечисловой VersionId в истории', () async {
    final client = FiasReleaseCatalogClient(
      fetchJson: (_) async => '''
        [
          {
            "VersionId": "release-11",
            "TextVersion": "БД ГАР от 03.12.2026",
            "GarXMLDeltaURL": "https://fias-file.nalog.ru/delta/11.zip"
          }
        ]
      ''',
    );

    await expectLater(
      client.findReleaseHistory(),
      throwsA(isA<FiasReleaseCatalogException>()),
    );
  });
}
