import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('AdrGarClassificationCandidatePlanner', () {
    test(
      'сопоставляет TYPENAME с атрибутами словаря и SOCR без автоназначения',
      () {
        final candidates = AdrGarClassificationCandidatePlanner.build(
          groups: const [
            GarObjectClassificationGroup(
              level: '4',
              typeName: 'г.',
              totalCount: 100,
              actualCount: 80,
              activeCount: 75,
              samples: ['Москва', 'Тула'],
            ),
            GarObjectClassificationGroup(
              level: '5',
              typeName: 'р-н',
              totalCount: 50,
              actualCount: 40,
              activeCount: 38,
              samples: ['Центральный'],
            ),
            GarObjectClassificationGroup(
              level: '6',
              typeName: 'исторический тип',
              totalCount: 3,
              actualCount: 0,
              activeCount: 0,
              samples: const [],
            ),
          ],
          dictionaryRows: const [
            {'ID': '1', 'LEVEL': '4', 'SHORTNAME': 'г.', 'NAME': 'город'},
            {'ID': '2', 'LEVEL': '5', 'SHORTNAME': 'р-н', 'NAME': 'район'},
            {'ID': '3', 'LEVEL': '6', 'SHORTNAME': 'п.', 'NAME': 'посёлок'},
          ],
          socrTables: const [
            AdrGarSocrTableSnapshot(
              tableName: 'ADR_GOROD',
              exists: true,
              hasSocrColumn: true,
              values: [AdrGarSocrValue(value: 'Г.', rowCount: 120)],
            ),
            AdrGarSocrTableSnapshot(
              tableName: 'ADR_REGION',
              exists: true,
              hasSocrColumn: true,
              values: [AdrGarSocrValue(value: 'р-н', rowCount: 50)],
            ),
            AdrGarSocrTableSnapshot(
              tableName: 'ADR_STREET',
              exists: true,
              hasSocrColumn: true,
              values: [AdrGarSocrValue(value: 'ул.', rowCount: 300)],
            ),
            AdrGarSocrTableSnapshot(
              tableName: 'ADR_PLAN_ELEMENT',
              exists: false,
              hasSocrColumn: false,
              values: [],
            ),
          ],
        );

        expect(candidates, hasLength(2));
        final city = candidates.firstWhere((item) => item.typeName == 'г.');
        expect(city.socrTableMatches, ['ADR_GOROD']);
        expect(city.dictionaryCandidates, hasLength(1));
        expect(city.dictionaryCandidates.single.matchingAttributeNames, [
          'SHORTNAME',
        ]);
        expect(city.dictionaryCandidates.single.levelMatches, isTrue);

        final district = candidates.firstWhere(
          (item) => item.typeName == 'р-н',
        );
        expect(district.socrTableMatches, ['ADR_REGION']);
        expect(district.dictionaryCandidates.single.levelMatches, isTrue);
      },
    );

    test(
      'сравнивает без учёта регистра и пробелов; LEVEL может отсутствовать',
      () {
        final candidates = AdrGarClassificationCandidatePlanner.build(
          groups: const [
            GarObjectClassificationGroup(
              level: '7',
              typeName: 'кв-л',
              totalCount: 10,
              actualCount: 10,
              activeCount: 10,
              samples: ['Первый'],
            ),
          ],
          dictionaryRows: const [
            {'SHORTNAME': 'КВ-Л'},
            {'SHORTNAME': 'квартал'},
          ],
          socrTables: const [
            AdrGarSocrTableSnapshot(
              tableName: 'ADR_GOROD',
              exists: true,
              hasSocrColumn: true,
              values: [AdrGarSocrValue(value: 'кв-л ', rowCount: 4)],
            ),
          ],
        );

        expect(candidates.single.dictionaryCandidates, hasLength(1));
        expect(
          candidates.single.dictionaryCandidates.single.levelMatches,
          isNull,
        );
        expect(candidates.single.socrTableMatches, ['ADR_GOROD']);
      },
    );

    test('игнорирует пустой TYPENAME и таблицы без SOCR', () {
      final candidates = AdrGarClassificationCandidatePlanner.build(
        groups: const [
          GarObjectClassificationGroup(
            level: '',
            typeName: '',
            totalCount: 5,
            actualCount: 5,
            activeCount: 5,
            samples: [],
          ),
        ],
        dictionaryRows: const [
          {'SHORTNAME': ''},
        ],
        socrTables: const [
          AdrGarSocrTableSnapshot(
            tableName: 'ADR_REGION',
            exists: true,
            hasSocrColumn: false,
            values: [],
          ),
        ],
      );

      expect(candidates.single.dictionaryCandidates, isEmpty);
      expect(candidates.single.socrTableMatches, isEmpty);
    });
  });
}
