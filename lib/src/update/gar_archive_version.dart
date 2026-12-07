/// Версия и дата данных, указанные внутри архива ГАР в version.txt.
class GarArchiveVersion {
  const GarArchiveVersion({
    required this.asOfDate,
    required this.label,
    required this.sequence,
  });

  /// Дата актуальности выгрузки из первой строки version.txt.
  final DateTime asOfDate;

  /// Строковая версия из второй строки, например v.238.
  final String label;

  /// Числовая часть label. Не является VersionId каталога ФНС.
  final int sequence;

  factory GarArchiveVersion.parse(String source) {
    final normalized = source.replaceFirst('\uFEFF', '');
    final lines = normalized
        .split(RegExp(r'\r\n?|\n'))
        .map((line) => line.trim())
        .toList();

    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    if (lines.length != 2 || lines.any((line) => line.isEmpty)) {
      throw const FormatException(
        'version.txt должен содержать дату и версию на двух строках.',
      );
    }

    final dateMatch = RegExp(r'^(\d{4})[.](\d{2})[.](\d{2})$')
        .firstMatch(lines[0]);
    if (dateMatch == null) {
      throw const FormatException(
        'Первая строка version.txt должна содержать дату в формате YYYY.MM.DD.',
      );
    }

    final year = int.parse(dateMatch.group(1)!);
    final month = int.parse(dateMatch.group(2)!);
    final day = int.parse(dateMatch.group(3)!);
    final date = DateTime.utc(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      throw const FormatException('В version.txt указана некорректная дата.');
    }

    final versionMatch = RegExp(
      r'^v\.(\d+)$',
      caseSensitive: false,
    ).firstMatch(lines[1]);
    if (versionMatch == null) {
      throw const FormatException(
        'Вторая строка version.txt должна содержать версию вида v.238.',
      );
    }

    final sequence = int.tryParse(versionMatch.group(1)!);
    if (sequence == null) {
      throw const FormatException(
        'Числовая часть версии version.txt выходит за допустимый диапазон.',
      );
    }

    return GarArchiveVersion(
      asOfDate: date,
      label: 'v.${versionMatch.group(1)!}',
      sequence: sequence,
    );
  }

  /// Сравнивает календарные даты, не пытаясь приравнять v.N к VersionId.
  bool hasSameDateAs(DateTime date) =>
      asOfDate.year == date.year &&
      asOfDate.month == date.month &&
      asOfDate.day == date.day;
}
