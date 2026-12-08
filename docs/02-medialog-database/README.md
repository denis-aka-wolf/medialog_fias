# 02. База данных Medialog

Раздел описывает структуру базы, адресные классификаторы, FIAC-таблицы и системные механизмы Medialog.

Планируемые документы:
- database-structure.md — сводная структура и источники.
- address-tables.md — ADR_OBLAST, ADR_REGION, ADR_GOROD, ADR_PLAN_ELEMENT, ADR_STREET.
- fiac-tables.md — FIAC_ADDROBJ и справочники FIAC_*.
- system-metadata.md — RM_TABLES, RM_FIELDS, RM_LINKS и другие метаданные.
- database-safety.md — ключи, триггеры, генераторы ID и ограничения записи.

Источники структуры: [addr.sql](../addr.sql) и [sys_rm_.sql](../sys_rm_.sql). Большой medialog.sql для этого анализа не используется.