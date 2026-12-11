# Результаты анализа структуры Medialog для импорта ГАР

## Источник и границы достоверности

Анализ выполнен по предоставленной выгрузке `Структура-базы-данных.txt`. Она содержит определения таблиц, индексов, триггеров, функций и процедур. В ней нет строковых данных адресных таблиц и содержимого `ID_VALUES`. Поэтому документ фиксирует подтверждённую структуру, но не делает выводов о фактических значениях ключей, распределениях SOCR, дублях AOGUID/OBJECTID или реальном состоянии связей в рабочей базе.

Наличие объекта в этой выгрузке не доказывает, что он включён и доступен в конкретной рабочей базе. Перед реализацией записи результаты необходимо сверить read-only запросами на целевом SQL Server.

## 1. Адресные таблицы ADR

Все пять PK имеют тип `INT NOT NULL` и в выгрузке не объявлены `IDENTITY`.

| Таблица | PK | Идентификаторы ГАР в структуре | Родительские поля | Существенные поля |
|---|---|---|---|---|
| `ADR_OBLAST` | `ADR_OBLAST_ID` | `AOGUID`; поля `OBJECTID` в этой таблице нет | Нет | `NAME VARCHAR(100)`, `SOCR VARCHAR(10)`, `CODE VARCHAR(20)`, `INDEKS VARCHAR(6)`, `OCATD VARCHAR(11)`, `ARCHIVE` |
| `ADR_REGION` | `ADR_REGION_ID` | `AOGUID`, `OBJECTID INT` | `ADR_OBLAST_ID` | `NAME VARCHAR(250)`, `SOCR VARCHAR(20)`, `CODE VARCHAR(20)`, `INDEKS VARCHAR(6)`, `OCATD VARCHAR(11)`, `ARCHIVE` |
| `ADR_GOROD` | `ADR_GOROD_ID` | `AOGUID`, `OBJECTID INT` | `PARENT_GOROD_ID`, `ADR_OBLAST_ID`, `ADR_REGION_ID` | `NAME VARCHAR(250)`, `SOCR VARCHAR(20)`, `CODE VARCHAR(100)`, `INDEKS VARCHAR(6)`, `NO_STREET`, `OCATD VARCHAR(11)`, `ARCHIVE`, `NEW_FIELD INT` |
| `ADR_PLAN_ELEMENT` | `ADR_PLAN_ELEMENT_ID` | `AOGUID`, `OBJECTID INT` | `ADR_GOROD_ID` | `NAME VARCHAR(255)`, `SOCR VARCHAR(20)`, `CODE VARCHAR(20)`, `INDEKS VARCHAR(6)`, `OCATD VARCHAR(11)`, `ARCHIVE` |
| `ADR_STREET` | `ADR_STREET_ID` | `AOGUID`, `OBJECTID INT` | `ADR_GOROD_ID`, `ADR_PLAN_ELEMENT_ID` | `NAME VARCHAR(255)`, `SOCR VARCHAR(20)`, `CODE VARCHAR(20)`, `INDEKS VARCHAR(6)`, `OCATD VARCHAR(11)`, `ARCHIVE` |

### Индексы идентификаторов

- В ADR-таблицах индексы по `AOGUID` не уникальные. Нельзя считать уникальность AOGUID гарантированной ограничением SQL Server.
- Индексы по `CODE` также не объявлены уникальными.
- Уникальным является системный индекс `KRN_GUID`, это внутренний GUID Medialog, а не идентификатор ГАР.
- В `ADR_STREET` индекс с именем `AOID_KEY` фактически построен по колонке `AOGUID`. Имя индекса не означает, что в таблице есть поле `AOID`.
- `ADR_STREET` содержит `OBJECTID INT), `AOGUID`, `ADR_GOROD_ID` и `ADR_PLAN_ELEMENT_ID`. Эти поля присутствуют в выгрузке, поэтому прежнее описание улиц как требующих уточнения полной структуры было неполным.
- В `ADR_OBLAST` поле `OBJECTID` в выгрузке отсутствует. Это необходимо учитывать в запросах сопоставления: общий запрос по OBJECTID ко всем пяти таблицам некорректен без проверки наличия колонки.

## 2. Проверки связей в триггерах

В выгрузке видны триггеры INSERT/UPDATE/DELETE для пяти ADR-таблиц.

Триггеры INSERT проверяют следующие родительские связи:

| Дочерняя таблица | Проверяемые адресные родители |
|---|---|
| `ADR_OBLAST` | Нет |
| `ADR_REGION` | `ADR_OBLAST` |
| `ADR_GOROD` | `ADR_OBLAST`, `ADR_REGION` |
| `ADR_PLAN_ELEMENT` | `ADR_GOROD` |
| `ADR_STREET` | `ADR_GOROD`, `ADR_PLAN_ELEMENT` |

Также INSERT-триггеры проверяют ссылки `KRN_CREATE_DATABASE_ID` и `KRN_MODIFY_DATABASE_ID` на `RM_DATABASES`.

Отдельное наблюдение: INSERT-триггер `ADR_GOROD` в выгрузке не проверяет `PARENT_GOROD_ID` через self-join. Это не доказывает, что поле не имеет иных ограничений в живой базе или прикладном коде. Перед формированием графа городов нужно отдельно проверить системные FK, триггеры и реальные значения.

В самой выгрузке не обнаружены текстовые определения ограничений `FOREIGN KEY`. Это не заменяет проверку системного каталога целевой базы: read-only discovery-скрипт отдельно запрашивает реальные FK.

### UPDATE-триггеры

UPDATE-триггеры ADR-таблиц сохраняют исходные значения `KRN_CREATE_DATE`, `KRN_CREATE_USER_ID`, `KRN_CREATE_DATABASE_ID`, `KRN_GUID` и назначают `KRN_MODIFY_DATE`, `KRN_MODIFY_USER_ID`, `KRN_MODIFY_DATABASE_ID` по контексту Medialog.

Следствие: импортёр не должен самостоятельно переносить или перезаписывать KRN-поля. При обновлении прикладных полей штатный UPDATE-триггер сам меняет служебные значения.

## 3. Защита от удаления адресных строк

DELETE-триггеры явно проверяют ссылки из прикладных таблиц. В выгрузке перечислены следующие зависимости:

| ADR-таблица | Прикладные ссылки, проверяемые DELETE-триггером |
|---|---|
| `ADR_OBLAST` | `DATA_EST_CERT_ADR.SUB_EKT_ROSSIYSKOY_FEDER`, `DATA_PMT_PATIENTS_HISTORY.KOD_TERRITORII`, `FM_ADR.REGION_ID`, `FP_ORG_INFO.ADR_OBLAST_ID`, `PATIENTS.KOD_TERRITORII`, `PATIENTS.PLACE_OF_BIRTH_OBLAST` |
| `ADR_REGION` | `DATA_ADDR_WORKPL_CHANGE.RAJON_ROSSII`, `DATA_PMT_PATIENTS_HISTORY.RAJON_ROSSII`, `PATIENTS.PLACE_OF_BIRTH_REGION`, `PATIENTS.RAJON_ROSSII` |
| `ADR_GOROD` | `DATA_ADDR_WORKPL_CHANGE.NASELENN_J_PUNKT1`, `DATA_PMT_PATIENTS_HISTORY.OBLAST_GOROD`, `FM_ADR.TOWN_ID`, `FP_ORG_INFO.ADR_GOROD_ID`, `PATIENTS.OBLAST_GOROD`, `PATIENTS.PLACE_OF_BIRTH_CITY`, `PATIENTS.REG_SETTLEMENT` |
| `ADR_STREET` | `DATA_ADDR_WORKPL_CHANGE.ULICA_MOSKVA`, `DATA_PMT_PATIENTS_HISTORY.ULICA_MOSKVA`, `FM_ADR.STREET_ID`, `FP_ORG_INFO.ADR_STREET_ID`, `PATIENTS.REG_STREET`, `PATIENTS.ULICA_MOSKVA` |
| `ADR_PLAN_ELEMENT` | В DELETE-триггере из выгрузки не видно аналогичных проверок ссылок; выполняется запись в `KRN_SYS_DELETE_TRACE_REALTIME`. Это не доказывает отсутствие ссылок в иных таблицах или коде. |

DELETE-триггеры также записывают удалённые строки в `KRN_SYS_DELETE_TRACE_REALTIME`. Физическое удаление адресных строк импортёром не допускается. Отсутствие объекта в новом выпуске не является командой на DELETE.

## 4. Генератор внутренних ID Medialog

В выгрузке присутствуют:

- таблица `dbo.ID_VALUES(KEY_NAME VARCHAR(30) NOT NULL PRIMARY KEY, LAST_VALUE INT)`;
- функция `dbo.ids_get_method()`;
- процедура `dbo.up_get_id(@KeyName, @Shift, @ID OUTPUT)`.

Функция `ids_get_method()` возвращает:
- `1` для режима `ID_VALUES);
- `2` для режима `IDENTITY);
- `3` для режима `SEQUENCES);
- `-1` для некорректной комбинации соответствующих объектов.

В выгрузке присутствует определение `ID_VALUES`; определения таблиц `ID_VALUES_IDENT` и `ID_VALUES_SEQ` как таблиц в ней не обнаружены. По логике функции это согласуется с режимом `ID_VALUES`, но фактическое значение `dbo.ids_get_method()` необходимо получить на целевой базе.

Процедура `up_get_id`:
1. начинает транзакцию;
2. увеличивает `ID_VALUES.LAST_VALUE) на `@Shift` с подсказками блокировки `UPDLOCK, ROWLOCK`;
3. создаёт строку `KEY_NAME), если её не было;
4. возвращает первый ID выделенного диапазона через `LAST_VALUE - @Shift + 1`;
5. фиксирует транзакцию, а при ошибке откатывает её.

В выгрузке не найдено вызовов `up_get_id` с ключами `ADR_OBLAST`, `ADR_REGION`, `ADR_GOROD`, `ADR_PLAN_ELEMENT` или `ADR_STREET`. Также выгрузка структуры не содержит строк таблицы `ID_VALUES), поэтому конкретные `KEY_NAME` и `LAST_VALUE` не подтверждены.

**Вывод:** механизм выделения ID известен, но ключи для пяти ADR-таблиц пока не подтверждены. Нельзя вызывать `up_get_id` в диагностике: вызов расходует диапазон ID. Нельзя использовать `MAX(PK)+1).

## 5. FIAC_ADDROBJ и причина блокировки FIAC-записи

В `FIAC_ADDROBJ` присутствуют:

- `FIAC_ADDROBJ_ID INT NOT NULL` как PK;
- `AOID VARCHAR(36) NOT NULL` с уникальным индексом `AOID_KEY`;
- `AOGUID VARCHAR(36)` с неуникальным индексом;
- `OBJECTID INT`, `PARENTOBJID INT`;
- `PREVID`, `NEXTID`, а также `PREVID_INT`, `NEXTID_INT`;
- поля статусов, кодов, дат и служебные KRN-поля.

В структуре нет доказательства, что `AOID` равен `AS_ADDR_OBJ.ID`, `OBJECTID) или `OBJECTGUID`. До обнаружения фактического происхождения AOID и способа выделения `FIAC_ADDROBJ_ID` запись в `FIAC_ADDROBJ` должна оставаться запрещённой.

В FIAC-справочниках `FIAC_CENTERST`, `FIAC_CURENTST`, `FIAC_OPERSTAT` видны отдельные PK и уникальные бизнес-ключи `CENTERSTID`, `CURENTSTID), `OPERSTATID`. Соответствие этих справочников кодам и статусам ГАР по одной только структуре не устанавливается.

## 6. Что проверить на живой базе следующим шагом

Запустить read-only скрипт `adr-fiac-contract-discovery.sql` на той базе Medialog, куда планируется импорт, и сохранить результаты всех наборов:

1. точные столбцы, типы, nullability, identity и default для ADR/FIAC;
2. PK и unique indexes;
3. определения и состояние триггеров;
4. объявленные FK, включая ограничения, которых нет в текстовой выгрузке;
5. фактический результат `dbo.ids_get_method()`;
6. строки `dbo.ID_VALUES` и кандидатные ключи;
7. определение `dbo.up_get_id`;
8. количество строк, NULL и дубли AOID/AOGUID/OBJECTID в FIAC.

После этого отдельно выполнить профиль данных ADR: распределение SOCR/ARCHIVE, пустые и повторяющиеся AOGUID/OBJECTID, фактическое заполнение родительских связей и ссылки из прикладных таблиц. Это уже данные живой базы, их нельзя вывести из DDL.

## 7. Текущий технический допуск

| Операция | Статус |
|---|---|
| Чтение ADR/FIAC | Разрешено |
| Staging ГАР в отдельной базе/SQLite | Разрешено |
| Диагностика и match preview | Разрешено |
| Построение плана-кандидата без SQL-записи | Разрешено |
| INSERT в ADR | Заблокирован до подтверждения ключей, классификации и родительских связей |
| UPDATE ADR | Заблокирован до утверждения правил сопоставления и полей обновления |
| DELETE ADR/FIAC | Запрещён |
| INSERT/UPDATE FIAC_ADDROBJ | Заблокирован до выяснения AOID и PK |
| Применение дельт к ADR/FIAC | Заблокировано до определения семантики операций и проверки цепочки выпусков |

