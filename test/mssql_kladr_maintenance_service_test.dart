import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  test('KLADR clear result reports absent table safely', () {
    const result = KladrClearResult(tableExists: false, deletedRows: 0);

    expect(result.tableExists, isFalse);
    expect(result.deletedRows, 0);
  });

  test('KLADR clear result reports removed row count', () {
    const result = KladrClearResult(tableExists: true, deletedRows: 1250);

    expect(result.tableExists, isTrue);
    expect(result.deletedRows, 1250);
  });
}
