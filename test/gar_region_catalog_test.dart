import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('FiasRegionCatalog', () {
    test('содержит встроенный справочник регионов без зависимости от ГАР', () {
      expect(FiasRegionCatalog.regions, hasLength(89));
      expect(
        FiasRegionCatalog.regions.map((region) => region.code).toSet(),
        hasLength(89),
      );
    });

    test('содержит известные коды субъектов и сохраняет ведущие нули', () {
      final byCode = {
        for (final region in FiasRegionCatalog.regions)
          region.code: region.name,
      };

      expect(byCode['01'], 'Республика Адыгея (Адыгея)');
      expect(byCode['16'], 'Республика Татарстан (Татарстан)');
      expect(byCode['50'], 'Московская область');
      expect(byCode['77'], 'г. Москва');
      expect(byCode['83'], 'Ненецкий автономный округ');
      expect(byCode['90'], 'Запорожская область');
      expect(byCode['95'], 'Херсонская область');
      expect(byCode.containsKey('99'), isFalse);
    });
  });
}
