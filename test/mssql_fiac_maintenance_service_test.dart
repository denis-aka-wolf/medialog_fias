import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  test('FIAC cleanup allowlist contains exactly the seven FIAC tables', () {
    expect(MssqlFiacMaintenanceService.fiacTables, hasLength(7));
    expect(
      MssqlFiacMaintenanceService.fiacTables.toSet(),
      hasLength(7),
    );
    expect(
      MssqlFiacMaintenanceService.fiacTables,
      containsAll(const [
        'FIAC_ADDROBJ',
        'FIAC_DADDROBJ',
        'FIAC_CENTERST',
        'FIAC_CURENTST',
        'FIAC_OPERSTAT',
        'FIAC_PARAMTYPES',
        'FIAC_SOCRBASE',
      ]),
    );
  });

  test('clear result sums removed rows and reports cleared tables', () {
    const result = FiacClearResult(
      clearedRowCounts: {
        'FIAC_ADDROBJ': 120,
        'FIAC_DADDROBJ': 15,
        'FIAC_SOCRBASE': 8,
      },
      missingTables: ['FIAC_CENTERST'],
    );

    expect(result.totalDeleted, 143);
    expect(result.clearedTableCount, 3);
    expect(result.missingTables, ['FIAC_CENTERST']);
  });
}
