# Аудит сопоставления ГАР и Medialog

## Назначение и источники
Документ фиксирует первый аудит перед реализацией SQL-импортёра. Основа:
- приложенная пользователем выгрузка структуры базы `Структура-базы-данных.txt`;
- `docs/addr.sql` и текущая документация проекта;
- нормативное описание формата выгрузки ГАР, приказ ФНС России от 13.05.2020 № ЕД-7-6/329@;
- результаты read-only проверок фактической рабочей базы Medialog, выполненных пользователем.

Аудит структуры не заменяет проверку фактических данных в рабочей базе. Все SQL-запросы в конце документа предназначены только для чтения.

## 1. Подтверждённая структура целевых таблиц

### 1.1. Результаты проверки фактической базы

Пользователь выполнил запросы непосредственно в SQL Server и сообщил следующие результаты:

- `DB_NAME()` вернул `medialog`;
- `@@SERVERNAME` вернул `MEDIALOG\MSSQL`;
- целевые таблицы находятся в схеме `dbo`;
- обнаружены `ADR_OBLAST`, `ADR_REGION`, `ADR_GOROD`, `ADR_PLAN_ELEMENT`, `ADR_STREET`, все семь таблиц `FIAC_*`, а также `FM_ADR`, `FM_ORG_ADR` и `KLADR`;
- в базе также присутствуют резервные таблицы `ADR_GOROD_BACKUP`, `ADR_OBLAST_BACKUP`, `ADR_PLAN_ELEMENT_BACKUP`, `ADR_REGION_BACKUP`, `ADR_STREET_BACKUP`;
- проверка `INFORMATION_SCHEMA.COLUMNS` подтвердила в фактической базе перечисленные ниже столбцы и типы для пяти таблиц `ADR_*` и семи таблиц `FIAC_*`. Имена и типы проверенных полей совпали с предоставленной выгрузкой структуры.

Важно: ранее полученная ошибка SQL Server 208 (`Invalid object name 'dbo.FIAC_ADDROBJ'`) не воспроизводится результатами последующих проверок в базе `medialog`. Причина первоначальной ошибки пока не установлена. При дальнейшем подключении приложения нужно явно проверять текущую базу и наличие объектов в ней.

### 1.2. Первичные ключи не являются IDENTITY

Пользователь выполнил проверку `sys.identity_columns` для ключевых столбцов целевых таблиц. Для каждого проверенного ключевого столбца `is_identity = 0`; значений identity seed/increment нет.

Подтверждённые ключевые столбцы:

| Таблица | Первичный ключ | IDENTITY |
|---|---|---|
| FIAC_ADDROBJ | FIAC_ADDROBJ_ID INT NOT NULL | Нет |
| FIAC_DADDROBJ | FIAC_DADDROBJ_ID INT NOT NULL | Нет |
| FIAC_CENTERST | FIAC_CENTERST_ID INT NOT NULL | Нет |
| FIAC_CURENTST | FIAC_CURENTST_ID INT NOT NULL | Нет |
| FIAC_OPERSTAT | FIAC_OPERSTAT_ID INT NOT NULL | Нет |
| FIAC_PARAMTYPES | FIAC_PARAMTYPES_ID INT NOT NULL | Нет |
| FIAC_SOCRBASE | FIAC_SOCRBASE_ID INT NOT NULL | Нет |
| ADR_OBLAST | ADR_OBLAST_ID INT NOT NULL | Нет |
| ADR_REGION | ADR_REGION_ID INT NOT NULL | Нет |
| ADR_GOROD | ADR_GOROD_ID INT NOT NULL | Нет |
| ADR_PLAN_ELEMENT | ADR_PLAN_ELEMENT_ID INT NOT NULL | Нет |
| ADR_STREET | ADR_STREET_ID INT NOT NULL | Нет |

В выводе диагностического запроса также присутствовали столбцы связей `ADR_GOROD.ADR_OBLAST_ID`, `ADR_GOROD.ADR_REGION_ID`, `ADR_REGION.ADR_OBLAST_ID`, `ADR_PLAN_ELEMENT.ADR_GOROD_ID`, `ADR_STREET.ADR_GOROD_ID` и `ADR_STREET.ADR_PLAN_ELEMENT_ID`. Это внешние ключи/поля связей, а не первичные ключи соответствующих таблиц.

Архитектурные следствия:
1. SQL Server не выдаёт значения этих ключей автоматически при INSERT.
2. Импортёр обязан получать внутренние ключи безопасным согласованным способом.
3. Запрещено использовать незащищённый шаблон `MAX(ID) + 1`: параллельные процессы могут получить одинаковый ID, а конкурентная запись приложения Medialog может привести к конфликту.
4. Нельзя считать `OBJECTID` ГАР заменой внутреннему PK Medialog. Это отдельный внешний идентификатор объекта.
5. Нельзя предполагать, что механизм генерации ключей можно менять независимо от приложения Medialog. Сначала необходимо проверить триггеры, хранимые процедуры, существующий код приложения и фактическую практику создания записей.
6. Возможные механизмы (например, централизованный счётчик с транзакционной блокировкой либо иной уже используемый Medialog механизм) остаются вариантами для исследования, а не утверждённым решением. SQL Server SEQUENCE также нельзя вводить без проверки совместимости с приложением и существующими правилами.

До подтверждения механизма выдачи ключей SQL-импортёр не должен выполнять INSERT в эти таблицы.

### FIAC_ADDROBJ

В приложенной структуре таблица содержит:
- первичный ключ `FIAC_ADDROBJ_ID INT NOT NULL`;
- `AOID VARCHAR(36) NOT NULL`, на него создан уникальный индекс `AOID_KEY`;
- `AOGUID VARCHAR(36)`;
- `OBJECTID INT`, `PARENTOBJID INT`;
- `PREVID_INT INT`, `NEXTID_INT INT`;
- исторические поля `PREVID VARCHAR(36)`, `NEXTID VARCHAR(36)`;
- атрибуты `FORMALNAME`, `OFFNAME`, `SHORTNAME`, `AOLEVEL`, даты, коды и статусы.

Следствия:
1. `AOID` обязателен и уникален. Его нельзя оставлять NULL, заполнять константой, случайным GUID или автоматически копировать из другого поля ГАР.
2. В схеме ГАР у записи AS_ADDR_OBJ есть три разных поля: `ID` (идентификатор записи), `OBJECTID` (числовой идентификатор объекта) и `OBJECTGUID` (GUID объекта). Ни одно из них нельзя объявить эквивалентом Medialog `AOID` без подтверждения происхождения старого поля.
3. `OBJECTID` в приложенной базе имеет тип SQL `INT`, хотя формат ГАР описывает числовые идентификаторы длиной до 19 цифр. Значения за пределами диапазона SQL INT должны блокировать импорт соответствующей записи/пакета, а не обрезаться и не преобразовываться с потерей точности.
4. Наличие `PREVID_INT` и `NEXTID_INT` позволяет отдельно хранить числовые ссылки ГАР, но назначать их можно только после проверки семантики и диапазона. Одноимённые строковые `PREVID`/`NEXTID` не являются местом для числового OBJECTID.
5. `PARENTOBJID` относится к административной иерархии и не выводится из PREVID/NEXTID.

### Прикладные ADR-таблицы

Подтверждены пять таблиц:
- `ADR_OBLAST`: `ADR_OBLAST_ID`, NAME(100), SOCR(10), CODE(20), INDEKS(6), OCATD(11), ARCHIVE, AOGUID, OBJECTID, CODE_sk;
- `ADR_REGION`: `ADR_REGION_ID`, NAME(250), SOCR(20), CODE(20), INDEKS(6), ADR_OBLAST_ID, OCATD(11), ARCHIVE, AOGUID, OBJECTID;
- `ADR_GOROD`: `ADR_GOROD_ID`, PARENT_GOROD_ID, NAME(250), CODE(100), SOCR(20), INDEKS(6), NO_STREET, ADR_OBLAST_ID, ADR_REGION_ID, OCATD(11), ARCHIVE, AOGUID, OBJECTID, NEW_FIELD;
- `ADR_PLAN_ELEMENT`: `ADR_PLAN_ELEMENT_ID`, NAME(255), SOCR(20), CODE(20), INDEKS(6), ADR_GOROD_ID, OCATD(11), ARCHIVE, AOGUID, OBJECTID;
- `ADR_STREET`: `ADR_STREET_ID`, NAME(255), SOCR(20), CODE(20), INDEKS(6), ADR_GOROD_ID, ADR_PLAN_ELEMENT_ID, OCATD(11), ARCHIVE, AOGUID, OBJECTID.

Во всех пяти таблицах также присутствуют служебные поля KRN. Их нельзя заполнять значениями из ГАР или обнулять при обновлении существующей строки.

Связи, подтверждённые триггерами схемы:
- ADR_REGION.ADR_OBLAST_ID -> ADR_OBLAST.ADR_OBLAST_ID;
- ADR_GOROD.ADR_OBLAST_ID -> ADR_OBLAST.ADR_OBLAST_ID;
- ADR_GOROD.ADR_REGION_ID -> ADR_REGION.ADR_REGION_ID;
- ADR_PLAN_ELEMENT.ADR_GOROD_ID -> ADR_GOROD.ADR_GOROD_ID;
- ADR_STREET.ADR_GOROD_ID -> ADR_GOROD.ADR_GOROD_ID;
- ADR_STREET.ADR_PLAN_ELEMENT_ID -> ADR_PLAN_ELEMENT.ADR_PLAN_ELEMENT_ID.

Эти связи являются прикладной моделью Medialog. Их нельзя строить простым копированием PARENTOBJID в ADR_*_ID: сначала требуется классифицировать уровень объекта ГАР и пройти административную иерархию до соответствующих узлов.

### Справочные FIAC-таблицы

В приложенной структуре также есть:
- `FIAC_DADDROBJ`: AOID обязателен, AOGUID, PARENTGUID, PLAINCODE;
- `FIAC_CENTERST`: CENTERSTID (обязателен, уникальный индекс), NAME;
- `FIAC_CURENTST`: CURENTSTID (обязателен, уникальный индекс), NAME;
- `FIAC_OPERSTAT`: OPERSTATID (обязателен, уникальный индекс), NAME;
- `FIAC_PARAMTYPES`: PARAM_ID, CODE, NAME, DESCRIPTION, UPDATEDATE, STARTDATE, ENDDATE, ARCHIVE;
- `FIAC_SOCRBASE`: LEVEL_, SCNAME, SOCRNAME, KOD_T_ST.

Соответствия этих таблиц справочникам ГАР должны быть оформлены отдельно. В частности, `OPERTYPEID` из AS_ADDR_OBJ/AS_OPERATION_TYPES не следует записывать в `OPERSTATUS` или `OPERSTATID`: это разные понятия. Справочник типов операций ГАР не подменяет справочник статусов старого ФИАС.

### FM_ADR

`FM_ADR` содержит пользовательские адреса и ссылки на прикладные ADR-таблицы. Он не является целевой таблицей загрузки. Загрузчик не выполняет в нём INSERT, UPDATE или DELETE, не меняет его ключи и не переписывает пользовательские адресные поля.

## 2. Предварительная матрица сопоставления AS_ADDR_OBJ

| Поле ГАР | Поле Medialog | Решение на текущем этапе |
|---|---|---|
| ID | Нет подтверждённого поля | Сохранять в staging как строку. Не использовать как AOID или внутренний PK |
| OBJECTID | FIAC_ADDROBJ.OBJECTID; ADR_*.OBJECTID | Кандидат на соответствие. Проверять диапазон SQL INT и уникальность в контексте выпуска |
| OBJECTGUID | FIAC_ADDROBJ.AOGUID; ADR_*.AOGUID | Семантически соответствующее GUID объекта. Не считать гарантированно уникальным ключом версии/строки ADR |
| NAME | FIAC_ADDROBJ.FORMALNAME / OFFNAME; ADR_*.NAME | Не назначать до подтверждения правил выбора имени и ограничений длины |
| TYPENAME | FIAC_ADDROBJ.SHORTNAME; ADR_*.SOCR | Кандидат. Проверить справочник типов и правила сокращений |
| LEVEL | FIAC_ADDROBJ.AOLEVEL; классификация ADR_* | Сверить коды со справочником уровней ГАР. Не считать соответствие доказанным только по названию столбца |
| OPERTYPEID | Нет прямого соответствия OPERSTATUS | Не переносить в OPERSTATUS/OPERSTATID |
| PREVID / NEXTID | FIAC_ADDROBJ.PREVID_INT / NEXTID_INT | Только после проверки фактической семантики, формата и диапазона. Строковые PREVID/NEXTID не заполнять числами |
| STARTDATE / ENDDATE / UPDATEDATE | Одноимённые даты FIAC_ADDROBJ | Кандидаты, проверить допустимость NULL, формат и историческую семантику |
| ISACTUAL / ISACTIVE | ACTSTATUS / CURRSTATUS | Не сопоставлять без отдельной таблицы истинности и подтверждения исторического значения |
| PARENTGUID | FIAC_ADDROBJ.PARENTGUID | Не брать из PREVID/NEXTID. Может быть разрешён через AS_ADM_HIERARCHY.PARENTOBJID -> AS_ADDR_OBJ.OBJECTID -> OBJECTGUID после проверки |
| Нет прямого поля | FIAC_ADDROBJ.AOID | Блокирующий вопрос. Не заполнять автоматически |

Ключевой источник родительских связей - AS_ADM_HIERARCHY. Для объекта из AS_ADDR_OBJ запись иерархии связывается по OBJECTID; родитель определяется через PARENTOBJID. Муниципальная иерархия AS_MUN_HIERARCHY остаётся отдельной и не должна подменять административную.

## 3. Преобразование в ADR_*

Прямой INSERT из AS_ADDR_OBJ в ADR_* запрещён. Алгоритм должен:
1. Построить индекс объектов ГАР по OBJECTID и OBJECTGUID.
2. Присоединить административную иерархию к объектам по OBJECTID.
3. Определить прикладной тип Medialog по проверенной таблице соответствия LEVEL и родительских уровней.
4. Определить родительские ключи Medialog через внутреннее отображение внешнего объекта ГАР -> ADR_*_ID.
5. Существующую строку сопоставлять по подтверждённым внешним ключам, не полагаясь только на AOGUID или только на имя.
6. Сохранять существующие ADR_*_ID и KRN_* поля.
7. Для новых строк отдельно определить безопасный способ выдачи ADR_*_ID. В приложенном описании таблиц поля *_ID указаны как INT NOT NULL [PK], но как ID выделяется приложением/ядром Medialog, из дампа не установлено. Проверка рабочей базы подтвердила, что эти ключи не IDENTITY. Нельзя использовать MAX(ID)+1 без подтверждённого механизма блокировки и конкуренции.
8. Не удалять строки, отсутствующие в новом пакете. Правила перевода в ARCHIVE требуют отдельной проверки.

## 4. Что ещё не доказано

До реализации записи в FIAC_ADDROBJ/ADR_* нужно закрыть вопросы:
- происхождение и семантика AOID в существующей базе;
- правила генерации FIAC_ADDROBJ_ID и ADR_*_ID в приложении Medialog;
- таблица истинности для ISACTUAL/ISACTIVE и ACTSTATUS/CURRSTATUS;
- соответствие LEVEL ГАР прикладным типам ADR_*;
- выбор NAME/FORMALNAME/OFFNAME и TYPENAME/SHORTNAME/SOCR;
- назначение FIAC_DADDROBJ и точный источник её строк в ГАР;
- источники и значения FIAC_CENTERST, FIAC_CURENTST, FIAC_OPERSTAT;
- правила синхронизации FIAC_PARAMTYPES и FIAC_SOCRBASE;
- наличие кодов/параметров в наборах AS_ADDR_OBJ_PARAMS и связанных справочниках;
- поведение триггеров и KRN-полей при пакетной вставке/обновлении.

## 5. Read-only SQL для проверки реальной базы

Запросы совместимы с SQL Server 2012 и ничего не изменяют.

### 5.1. Статистика AOID и связь с GUID

```sql
SELECT
    COUNT(*) AS total_rows,
    COUNT(DISTINCT AOID) AS distinct_aoid,
    COUNT(AOGUID) AS rows_with_aoguid,
    SUM(CASE WHEN AOID = AOGUID THEN 1 ELSE 0 END) AS aoid_equals_aoguid,
    SUM(CASE WHEN AOID LIKE
        '[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]%'
        THEN 1 ELSE 0 END) AS aoid_guid_shape
FROM dbo.FIAC_ADDROBJ;
```

### 5.2. Примеры существующих идентификаторов

```sqlSELECT TOP 30
    FIAC_ADDROBJ_ID,
    AOID,
    AOGUID,
    OBJECTID,
    PARENTOBJID,
    PREVID,
    NEXTID,
    PREVID_INT,
    NEXTID_INT,
    FORMALNAME,
    OFFNAME,
    SHORTNAME,
    AOLEVEL,
    ACTSTATUS,
    CURRSTATUS,
    OPERSTATUS
FROM dbo.FIAC_ADDROBJ
ORDER BY FIAC_ADDROBJ_ID;
```

Перед отправкой результата можно скрыть названия населённых пунктов, если это требуется. Идентификаторы и типовые соотношения полей важнее текстовых названий.

### 5.3. Механизм генерации ключей и defaults

```sql
SELECT
    t.name AS table_name,
    c.name AS column_name,
    c.is_identity,
    dc.definition AS default_definition
FROM sys.tables AS t
INNER JOIN sys.columns AS c
    ON c.object_id = t.object_id
LEFT JOIN sys.default_constraints AS dc
    ON dc.parent_object_id = c.object_id
   AND dc.parent_column_id = c.column_id
WHERE t.schema_id = SCHEMA_ID('dbo')
  AND (
       (t.name IN ('FIAC_ADDROBJ', 'FIAC_DADDROBJ')
        AND c.name IN ('FIAC_ADDROBJ_ID', 'FIAC_DADDROBJ_ID'))
    OR (t.name = 'ADR_OBLAST' AND c.name = 'ADR_OBLAST_ID')
    OR (t.name = 'ADR_REGION' AND c.name = 'ADR_REGION_ID')
    OR (t.name = 'ADR_GOROD' AND c.name = 'ADR_GOROD_ID')
    OR (t.name = 'ADR_PLAN_ELEMENT' AND c.name = 'ADR_PLAN_ELEMENT_ID')
    OR (t.name = 'ADR_STREET' AND c.name = 'ADR_STREET_ID')
  )
ORDER BY t.name, c.column_id;
```


### 5.3.1. Фактическая проверка DEFAULT для PK и полей связей

Пользователь выполнил расширенную проверку sys.columns и sys.default_constraints в фактической базе medialog. В результате для всех выведенных строк IS_IDENTITY = 0, DEFAULT_DEFINITION = NULL.

Для первичных ключей целевых таблиц это дополнительно подтверждает:
- FIAC_ADDROBJ.FIAC_ADDROBJ_ID;
- FIAC_DADDROBJ.FIAC_DADDROBJ_ID;
- FIAC_CENTERST.FIAC_CENTERST_ID;
- FIAC_CURENTST.FIAC_CURENTST_ID;
- FIAC_OPERSTAT.FIAC_OPERSTAT_ID;
- FIAC_PARAMTYPES.FIAC_PARAMTYPES_ID;
- FIAC_SOCRBASE.FIAC_SOCRBASE_ID;
- ADR_OBLAST.ADR_OBLAST_ID;
- ADR_REGION.ADR_REGION_ID;
- ADR_GOROD.ADR_GOROD_ID;
- ADR_PLAN_ELEMENT.ADR_PLAN_ELEMENT_ID;
- ADR_STREET.ADR_STREET_ID.

Также запрос вернул поля связей без DEFAULT:
- ADR_GOROD.ADR_OBLAST_ID, ADR_GOROD.ADR_REGION_ID;
- ADR_REGION.ADR_OBLAST_ID;
- ADR_PLAN_ELEMENT.ADR_GOROD_ID;
- ADR_STREET.ADR_GOROD_ID, ADR_STREET.ADR_PLAN_ELEMENT_ID.

В выдаче дополнительно присутствовали одноимённые ключевые/связующие столбцы пяти таблиц ADR_*_BACKUP и поля FP_ORG_INFO.ADR_OBLAST_ID, FP_ORG_INFO.ADR_GOROD_ID, FP_ORG_INFO.ADR_STREET_ID. Они попали в результат из-за фильтра по именам столбцов; это не означает, что резервные таблицы или FP_ORG_INFO входят в набор целевых таблиц загрузчика.

Практический вывод: SQL Server не подставляет значения ни для внутренних PK, ни для перечисленных связей. При INSERT загрузчик должен явно передавать корректные внутренние ключи и FK. Отсутствие DEFAULT у FK не отменяет возможности NULL, если сам столбец допускает NULL; допустимость конкретной связи определяется схемой и правилами предметной модели. Вывод не распространяется автоматически на другие столбцы таблиц.

### 5.4. Триггеры целевых таблиц

```sql
SELECT
    OBJECT_NAME(parent_id) AS table_name,
    name AS trigger_name,
    is_disabled
FROM sys.triggers
WHERE parent_class = 1
  AND OBJECT_NAME(parent_id) IN (
      'FIAC_ADDROBJ', 'FIAC_DADDROBJ',
      'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD',
      'ADR_PLAN_ELEMENT', 'ADR_STREET'
  )
ORDER BY table_name, trigger_name;
```


#### 5.4.1. Фактический результат проверки триггеров

Пользователь выполнил запрос 5.4 непосредственно в базе `medialog`. Получено 18 триггеров, все включены (`is_disabled = 0`):

| Таблица | Триггеры | Количество |
|---|---|---:|
| ADR_GOROD | tD_ADR_GOROD, tI_ADR_GOROD, tU_ADR_GOROD | 3 |
| ADR_OBLAST | tD_ADR_OBLAST, tI_ADR_OBLAST, tU_ADR_OBLAST | 3 |
| ADR_PLAN_ELEMENT | tD_ADR_PLAN_ELEMENT, tI_ADR_PLAN_ELEMENT, tU_ADR_PLAN_ELEMENT | 3 |
| ADR_REGION | tD_ADR_REGION, tI_ADR_REGION, tU_ADR_REGION | 3 |
| ADR_STREET | tD_ADR_STREET, tI_ADR_STREET, tU_ADR_STREET | 3 |
| FIAC_ADDROBJ | tD_FIAC_ADDROBJ, tI_FIAC_ADDROBJ, tU_FIAC_ADDROBJ | 3 |
| FIAC_DADDROBJ | Не обнаружены | 0 |

Все 18 найденных триггеров активны. На каждой из пяти прикладных таблиц ADR_* и на FIAC_ADDROBJ присутствуют отдельные триггеры INSERT, UPDATE и DELETE. На FIAC_DADDROBJ триггеры в рамках этой проверки не обнаружены.

Архитектурные следствия:
1. До изучения тел триггеров нельзя считать INSERT/UPDATE/DELETE в ADR_* и FIAC_ADDROBJ простыми операциями над одной таблицей.
2. Перед проектированием пакетной записи необходимо выяснить, какие поля и связанные таблицы затрагивает каждый триггер, выполняет ли он генерацию/проверку ключей, аудит, каскадные действия или изменение служебных KRN-полей.
3. Наличие триггеров само по себе не доказывает конкретное поведение. Решения о порядке загрузки, отключении триггеров или обходе их логики принимать нельзя до чтения определений и проверки зависимостей.
4. Триггеры не являются подтверждённым механизмом генерации PK: их определения ещё не изучены.

Для следующего этапа используется read-only запрос к определениям триггеров:

```sql
SELECT
    OBJECT_NAME(t.parent_id) AS table_name,
    t.name AS trigger_name,
    m.definition
FROM sys.triggers AS t
INNER JOIN sys.sql_modules AS m
    ON m.object_id = t.object_id
WHERE t.parent_class = 1
  AND t.is_disabled = 0
  AND OBJECT_NAME(t.parent_id) IN (
      'FIAC_ADDROBJ',
      'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD',
      'ADR_PLAN_ELEMENT', 'ADR_STREET'
  )
ORDER BY table_name, trigger_name;
```

Запрос предназначен только для чтения. В выборку намеренно включены все 18 активных триггеров; определений может быть много, поэтому результат следует анализировать полностью, не ограничиваясь первыми строками.


#### 5.4.2. Анализ фактических определений триггеров

Пользователь предоставил определения всех 18 активных триггеров. По изученному тексту установлено следующее.

**INSERT: проверка ссылок**
- `ADR_GOROD`: проверяются ссылки `ADR_OBLAST_ID` -> `ADR_OBLAST`, `ADR_REGION_ID` -> `ADR_REGION`, а также `KRN_CREATE_DATABASE_ID` и `KRN_MODIFY_DATABASE_ID` -> `RM_DATABASES`.
- `ADR_REGION`: проверяются `ADR_OBLAST_ID` -> `ADR_OBLAST` и оба KRN-поля базы данных -> `RM_DATABASES`.
- `ADR_PLAN_ELEMENT`: проверяются `ADR_GOROD_ID` -> `ADR_GOROD` и оба KRN-поля базы данных -> `RM_DATABASES`.
- `ADR_STREET`: проверяются `ADR_GOROD_ID` -> `ADR_GOROD`, `ADR_PLAN_ELEMENT_ID` -> `ADR_PLAN_ELEMENT` и оба KRN-поля базы данных -> `RM_DATABASES`.
- `ADR_OBLAST` и `FIAC_ADDROBJ`: проверяются оба KRN-поля базы данных -> `RM_DATABASES`.

Во всех этих проверках NULL для проверяемых FK/KRN-полей явно допускается. Триггеры проверяют существование родительской строки, если значение задано. В показанных INSERT-триггерах нет генерации первичных ключей.

**UPDATE: служебные поля KRN**
Все шесть UPDATE-триггеров (`ADR_OBLAST`, `ADR_REGION`, `ADR_GOROD`, `ADR_PLAN_ELEMENT`, `ADR_STREET`, `FIAC_ADDROBJ`):
- сохраняют исходные значения `KRN_CREATE_DATE`, `KRN_CREATE_USER_ID`, `KRN_CREATE_DATABASE_ID` и `KRN_GUID` через `COALESCE(deleted, inserted)`;
- устанавливают `KRN_MODIFY_DATE` по серверному времени, предварительно убирая миллисекунды;
- устанавливают `KRN_MODIFY_USER_ID` через `dbo.get_session_param('MEDECINS_ID')`;
- устанавливают `KRN_MODIFY_DATABASE_ID` по локальной записи `RM_DATABASES` с `IS_LOCAL = 1`;
- используют защиту от повторного входа через `TRIGGER_NESTLEVEL`.

Следствие: обычный UPDATE этих таблиц автоматически меняет KRN-поля. Импортёр не должен пытаться вручную подменять эти значения и должен учитывать, что триггер зависит от контекста сессии и наличия локальной записи в `RM_DATABASES`.

**DELETE: защита используемых адресов и журналирование**
- `ADR_GOROD`: удаление блокируется, если ID используется в `DATA_ADDR_WORKPL_CHANGE`, `DATA_PMT_PATIENTS_HISTORY`, `FM_ADR`, `FP_ORG_INFO` или перечисленных полях `PATIENTS).
- `ADR_OBLAST`: удаление блокируется при ссылках из `DATA_EST_CERT_ADR`, `DATA_PMT_PATIENTS_HISTORY`, `FM_ADR`, `FP_ORG_INFO` и перечисленных полей `PATIENTS).
- `ADR_REGION`: удаление блокируется при ссылках из `DATA_ADDR_WORKPL_CHANGE`, `DATA_PMT_PATIENTS_HISTORY` и перечисленных полей `PATIENTS).
- `ADR_STREET`: удаление блокируется при ссылках из `DATA_ADDR_WORKPL_CHANGE`, `DATA_PMT_PATIENTS_HISTORY`, `FM_ADR`, `FP_ORG_INFO` и перечисленных полей `PATIENTS).
- `ADR_PLAN_ELEMENT` и `FIAC_ADDROBJ`: в показанных DELETE-триггерах проверок ссылок нет.

Все шесть DELETE-триггеров записывают удалённую строку в `KRN_SYS_DELETE_TRACE_REALTIME`, передавая имя таблицы, внутренний ID, KRN_GUID, пользователя из параметра сессии и KRN_CREATE_DATABASE_ID.

Перечни ссылок выше отражают только проверки, обнаруженные в текстах этих триггеров. Они не доказывают отсутствие других зависимостей, например внешних ключей, процедур, фоновых задач или логики приложения.

**Общие условия выполнения**
Каждый изученный триггер сначала проверяет `dbo.TriggersEnabled()`; при результате 0 его основная логика пропускается. Это не основание отключать триггеры при импорте: назначение и область действия функции ещё не исследованы. Ошибки проверок вызывают `RAISERROR` и `ROLLBACK TRANSACTION`.

Практические решения:
1. Не удалять и не пересоздавать существующие строки ADR_* в рамках синхронизации. Особенно опасно удаление: оно может быть запрещено из-за пользовательских и медицинских данных, а успешное удаление оставляет след в системной таблице.
2. Обновлять существующие строки по устойчивому внешнему сопоставлению, сохраняя внутренние PK; учитывать автоматическое обновление KRN-полей.
3. При вставке сначала обеспечить наличие родительских ADR-строк и корректных KRN-ссылок на `RM_DATABASES`. NULL допустим только там, где он разрешён структурой и правилами модели.
4. Не считать триггеры механизмом генерации PK: в изученных определениях такой логики нет.
5. Не отключать триггеры и не менять `dbo.TriggersEnabled()` без отдельного анализа ядра Medialog.



### 5.5. Поиск SQL-объектов, использующих внутренние ключи

Пользователь выполнил read-only поиск определений хранимых процедур, функций и представлений по упоминаниям ключевых столбцов целевых таблиц (FIAC_ADDROBJ_ID, ADR_OBLAST_ID, ADR_REGION_ID, ADR_GOROD_ID, ADR_PLAN_ELEMENT_ID, ADR_STREET_ID).

В фактической базе найден только один объект:

| Схема | Объект | Тип |
|---|---|---|
| dbo | fmAdrToString | SQL_SCALAR_FUNCTION |

Других процедур, функций или представлений, содержащих указанные имена ключевых столбцов, запрос не обнаружил. По одному имени нельзя установить назначение функции и исключить её участие в адресной логике; требуется изучить определение. Сам факт обнаружения функции не подтверждает наличие в ней механизма генерации внутренних ID.

Следующий шаг аудита: получить текст определения dbo.fmAdrToString и проверить, выполняет ли функция только форматирование адреса или содержит дополнительную логику.


#### 5.5.1. Изучение dbo.fmAdrToString

Пользователь предоставил определение скалярной функции dbo.fmAdrToString(@FM_ADR_ID INT), возвращающей VARCHAR(255).

Функция читает строку FM_ADR по FM_ADR_ID и присоединяет:
- ADR_OBLAST по FM_ADR.region_id = ADR_OBLAST.ADR_OBLAST_ID;
- ADR_GOROD по FM_ADR.town_id = ADR_GOROD.ADR_GOROD_ID;
- родительский город по ADR_GOROD.PARENT_GOROD_ID;
- ADR_STREET по FM_ADR.street_id = ADR_STREET.ADR_STREET_ID.

Если FM_ADR.ADRES_NE_KLADR = 1, результатом становится текст FM_ADR.ADR. Иначе функция формирует адрес из названия области (с проверкой совпадения первых 11 символов CODE), родительского/основного города, улицы и полей DOM, korpus, stroenie. Результат ограничивается 255 символами; для чтения таблиц используются WITH (NOLOCK).

Функция не содержит INSERT, UPDATE, DELETE или логики выдачи новых ключей. Она использует внутренние ID как условия соединения и относится к форматированию пользовательского адреса. Следовательно, обнаружение dbo.fmAdrToString не закрывает вопрос о механизме генерации PK.


#### 5.6. Поиск SQL-модулей с операциями записи или вычисления ID

Пользователь выполнил read-only поиск хранимых процедур, функций и представлений, в определениях которых одновременно присутствуют упоминания целевых адресных таблиц (ADR_OBLAST, ADR_REGION, ADR_GOROD, ADR_PLAN_ELEMENT, ADR_STREET, FIAC_ADDROBJ) и одна из конструкций MAX(, INSERT или NEXT VALUE FOR.

Запрос вернул пустой результат. Следовательно, среди SQL-модулей, доступных через sys.sql_modules и попадающих под условия поиска, такие сочетания текста не обнаружены. Это не доказывает отсутствия механизма генерации ключей: он может находиться в клиентском приложении, динамическом SQL, SQL Agent, иных объектах или использовать другой шаблон кода.

Для дальнейшего исследования отдельно проверяются объекты базы, предназначенные для выдачи последовательных значений и хранения счётчиков.


#### 5.7. Обнаружение потенциальных таблиц счётчиков и ключей

Пользователь выполнил read-only поиск таблиц и последовательностей по фрагментам имён COUNTER, NUM, GEN, IDENT, KEY, ADR и FIAC. Среди результатов обнаружены:
- dbo.COUNTERS;
- dbo.RM_KEYS_CENTER;
- dbo.RM_KEYS_LOCAL;
- dbo.MSS_KEYS;
- dbo.IMP_SEARCH_KEYS и dbo.RM_SEARCH_KEYS;
- целевые ADR_* и FIAC_* таблицы, а также резервные ADR_*_BACKUP.

В частности, dbo.COUNTERS является кандидатом на централизованное хранение счётчиков. RM_KEYS_CENTER и RM_KEYS_LOCAL также требуют проверки, но по именам нельзя установить их назначение или связь с ключами адресных таблиц. Наличие таблиц в выдаче поиска по имени не доказывает, что они участвуют в генерации PK.

Следующий этап: изучить структуру dbo.COUNTERS, затем её данные и SQL-код, который к ней обращается. До подтверждения назначения не изменять эти таблицы и не использовать их для выдачи ID.


#### 5.7.1. Структура dbo.COUNTERS

Пользователь проверил столбцы dbo.COUNTERS в фактической базе. Таблица содержит 19 столбцов:
- COUNTERS_ID: INT NOT NULL, не IDENTITY;
- NAME: VARCHAR(100) NOT NULL;
- TEMPLATE: VARCHAR(50) NULL;
- KEY_NAME: VARCHAR(30) NOT NULL;
- LAST_RESET_DATE: DATETIME NULL;
- RESET_HOUR, RESET_PERIOD, INITIAL_VALUE, LAST_VALUE: INT NULL;
- RESET_PERIOD_MEASURE: VARCHAR(1) NULL;
- IS_SYSTEM, IS_AUTOCREATED: BIT NULL;
- KRN_CREATE_DATE, KRN_CREATE_USER_ID, KRN_MODIFY_DATE, KRN_MODIFY_USER_ID, KRN_CREATE_DATABASE_ID, KRN_MODIFY_DATABASE_ID, KRN_GUID: служебные поля KRN.

Для COUNTERS_ID не задан IDENTITY и не обнаружен DEFAULT. NAME и KEY_NAME обязательны; у ряда параметров счётчика допускается NULL. Для KRN-полей в структуре обнаружены DEFAULT-функции: TruncDateTimeToSeconds(), GetExternalUserID(), GetHostDataBaseID(), pmt_guid().

Структура совместима с гипотезой, что COUNTERS хранит именованные счётчики с шаблоном, ключом, последним/начальным значением и параметрами сброса. Однако назначение KEY_NAME, правила изменения LAST_VALUE, способ получения следующего значения и связь с адресными PK пока не доказаны. Не выполнять INSERT/UPDATE и не использовать таблицу для генерации ключей до изучения её строк и кода, который к ней обращается.


#### 5.7.2. Фактические записи dbo.COUNTERS

Пользователь выполнил read-only выборку всех записей dbo.COUNTERS. Получено 74 строки с COUNTERS_ID от 1 до 74.

По представленным NAME и KEY_NAME записи относятся к нумерации документов, карт, обращений, звонков, талонов и других прикладных сущностей Medialog (например, FM_CONTR.CODE, FM_CLINK.CODE, FM_CLINK_PATIENTS.POLICE, N_stact_karty, CALLS_COUNTER). Среди показанных строк нет явного счётчика для ADR_OBLAST, ADR_REGION, ADR_GOROD, ADR_PLAN_ELEMENT, ADR_STREET или FIAC_ADDROBJ.

В таблице действительно хранятся INITIAL_VALUE и LAST_VALUE, а для части счётчиков заданы параметры сброса. Однако сами записи не показывают, как приложение атомарно получает следующее значение, и не подтверждают использование dbo.COUNTERS для генерации первичных ключей адресных таблиц. На текущем этапе COUNTERS нельзя использовать как источник адресных PK.

Следующий шаг: найти определения SQL-модулей и триггеров, которые обращаются к dbo.COUNTERS или его полям, чтобы установить API и правила работы счётчика. Отдельно остаётся проверить RM_KEYS_CENTER и RM_KEYS_LOCAL.


#### 5.7.3. SQL-модули, использующие dbo.COUNTERS

Поиск по определениям SQL-модулей с упоминаниями `COUNTERS`, `LAST_VALUE` или `KEY_NAME` выявил:
- процедуры `dbo.ids_delete_key`, `dbo.ids_select_all`, `dbo.ids_set_value`;
- процедуры `dbo.up_get_counter_value`, `dbo.up_get_id`;
- триггеры `dbo.tD_COUNTERS`, `dbo.tI_COUNTERS`;
- триггеры `dbo.tI_HO_PASS_TYPE`, `dbo.tI_LAB_CONTTYPE`, `dbo.tI_PL_EXAM`.

Это подтверждает наличие в БД отдельных процедур и триггеров для работы со счётчиками и ID. Однако по одним именам нельзя установить, какие таблицы/ключи они обслуживают, как обеспечивается атомарность и применимы ли они к адресным таблицам. Следующий шаг - изучить определения этих SQL-модулей, в первую очередь `up_get_counter_value`, `up_get_id`, `ids_set_value` и триггеров `tI_COUNTERS`/`tU_COUNTERS`/`tD_COUNTERS`.

## 6. Условие перехода к SQL-импортёру

Реализацию SQL-записи начинаем только после:
- проверки фактических AOID и механизма выдачи внутренних ключей на тестовой базе;
- утверждения таблиц соответствия LEVEL -> ADR_*;
- утверждения правил статусов и выбора названий;
- отдельного определения источников справочников FIAC_*;
- определения поведения триггеров и служебных KRN-полей.

До закрытия этих пунктов допустимы только staging, диагностические отчёты и тесты преобразования без записи в рабочие таблицы.


#### 5.7.4. Изучение процедур генерации ID и счётчиков

Пользователь предоставил определения найденных процедур и триггеров. Изучены dbo.up_get_id, dbo.up_get_counter_value, dbo.ids_set_value, dbo.ids_select_all, dbo.ids_delete_key, а также триггеры tD_COUNTERS, tI_COUNTERS, tU_COUNTERS и триггеры таблиц, ссылающихся на COUNTERS.

**Разделение двух механизмов**

1. dbo.up_get_id(@KeyName, @Shift, @ID OUTPUT) работает с таблицей ID_VALUES, а не с COUNTERS. Процедура открывает транзакцию, обновляет строку по KEY_NAME с блокировками UPDLOCK и ROWLOCK, увеличивая LAST_VALUE на @Shift; если строки нет, вставляет новую с LAST_VALUE = @Shift; возвращает LAST_VALUE - @Shift + 1 через выходной параметр; при ошибке откатывает транзакцию. При @Shift = 1 первая выдача для нового ключа будет 1. При большем шаге процедура резервирует диапазон; фактическое использование такого режима адресными таблицами не проверено. Процедура выполняется с контекстом _PMT_IDS.

2. dbo.up_get_counter_value(@KeyName, @Shift, @Value OUTPUT, @Template OUTPUT) работает с COUNTERS. Она при необходимости создаёт счётчик через up_get_id 'COUNTERS', 1, затем блокирует строку COUNTERS с ROWLOCK, UPDLOCK, HOLDLOCK, рассчитывает сброс по RESET_PERIOD_MEASURE (D/W/M/Y), применяет шаг и обновляет LAST_VALUE. Комментарий в определении указывает, что процедура возвращает фактический LAST_VALUE после обновления. Это механизм прикладной нумерации, а не доказанный генератор PK адресных таблиц.

**Настройка механизма ID**

Процедуры ids_set_value, ids_select_all и ids_delete_key показывают, что в системе предусмотрены три варианта хранения генераторов: метод 1 - таблица ID_VALUES; метод 2 - отдельные таблицы с IDENTITY, конфигурация в ID_VALUES_IDENT; метод 3 - SQL SEQUENCE, конфигурация в ID_VALUES_SEQ.

ids_set_value задаёт начальное значение (в комментарии прямо указано, что @NEW_VALUE будет выдано первым вызовом up_get_id) и может создавать/пересоздавать вспомогательную таблицу или последовательность. ids_delete_key удаляет соответствующую настройку и объект. Эти процедуры изменяют схему/данные и для аудита не вызывались. ids_select_all читает значения в зависимости от dbo.ids_get_method().

Важная оговорка: предоставленное определение up_get_id непосредственно обращается к ID_VALUES, тогда как вспомогательные процедуры поддерживают три метода. По одному этому набору определений нельзя заключить, какой метод настроен в данной базе и согласуется ли реализация up_get_id с выбранным методом. Требуется read-only проверка dbo.ids_get_method(), конфигурационных таблиц и их содержимого.

**Триггеры COUNTERS**

- tI_COUNTERS проверяет, что заданные KRN_CREATE_DATABASE_ID и KRN_MODIFY_DATABASE_ID, если они не NULL, существуют в RM_DATABASES.
- tU_COUNTERS сохраняет исходные KRN_CREATE_* и KRN_GUID, обновляет KRN_MODIFY_DATE/USER_ID/DATABASE_ID; логика аналогична ранее изученным UPDATE-триггерам адресных таблиц.
- tD_COUNTERS запрещает удаление счётчика, если на него ссылаются HO_PASS_TYPE.COUNTERS_ID или PL_EXAM.COUNTERS_BCODE_ID, и записывает удаление в KRN_SYS_DELETE_TRACE_REALTIME.
- tI_HO_PASS_TYPE, tI_LAB_CONTTYPE, tI_PL_EXAM проверяют ссылки на COUNTERS при вставке соответствующих записей. Эти триггеры не создают ID для адресных таблиц.

**Вывод для загрузчика**

Наличие up_get_id подтверждает, что в Medialog существует транзакционный API выдачи внутренних ID через именованные ключи. Но пока не установлены активный метод dbo.ids_get_method(); содержимое и схема ID_VALUES, ID_VALUES_IDENT, ID_VALUES_SEQ; соглашение об именах KEY_NAME для PK целевых ADR_* и FIAC_* таблиц; фактическое использование up_get_id приложением при вставке строк в эти таблицы; права и контекст выполнения, необходимые отдельному подключению загрузчика.

Поэтому пока нельзя вызывать up_get_id с самостоятельно придуманными именами ключей или считать, что подходящие ключи уже зарегистрированы. Нельзя также применять ids_set_value, ids_delete_key либо менять генератор. До завершения проверки все операции остаются read-only, а INSERT в целевые адресные таблицы заблокирован.

Следующий шаг: одним read-only запросом проверить определение dbo.ids_get_method и структуру/содержимое ID_VALUES, ID_VALUES_IDENT, ID_VALUES_SEQ. Затем отдельно сопоставить найденные KEY_NAME с PK адресных таблиц.

#### 5.7.5. Подтверждение активного метода генерации ID

Пользователь выполнил read-only запрос к dbo.ids_get_method() и системным объектам ID_VALUES, ID_VALUES_IDENT и ID_VALUES_SEQ.

Получены следующие результаты:
- dbo.ids_get_method существует как скалярная функция;
- функция возвращает 1, если существует dbo.ID_VALUES и отсутствуют dbo.ID_VALUES_IDENT и dbo.ID_VALUES_SEQ;
- в фактической базе обнаружена dbo.ID_VALUES (USER_TABLE);
- dbo.ID_VALUES_IDENT и dbo.ID_VALUES_SEQ в результате отсутствуют;
- функция документирует значения: -1 — некорректная комбинация таблиц, 1 — ID_VALUES, 2 — IDENTITY, 3 — SEQUENCES.

Следовательно, текущая конфигурация базы соответствует методу 1 — хранение генераторов в dbo.ID_VALUES. Это согласуется с реализацией dbo.up_get_id, ранее предоставленной пользователем: процедура непосредственно обновляет/создаёт строки ID_VALUES с транзакционными блокировками и возвращает выданный диапазон ID.

Это подтверждает активный тип хранилища генераторов, но ещё не подтверждает, какие KEY_NAME зарегистрированы для FIAC_* и ADR_* таблиц. Структура и содержимое dbo.ID_VALUES пока не изучены. Нельзя вызывать up_get_id с самостоятельно придуманными ключами, менять значения генераторов или выполнять INSERT в целевые адресные таблицы до проверки этих данных.

Следующий шаг аудита: получить структуру dbo.ID_VALUES, после чего отдельным read-only запросом изучить её фактические строки и определить, есть ли ключи, связанные с адресными таблицами.


#### 5.7.6. Структура dbo.ID_VALUES

Пользователь выполнил read-only запрос к INFORMATION_SCHEMA.COLUMNS для dbo.ID_VALUES. Подтверждены два столбца:

| Столбец | Тип | NULL | DEFAULT |
|---|---|---|---|
| KEY_NAME | varchar(30) | Нет | Нет |
| LAST_VALUE | int | Да | Нет |

Таблица представляет собой хранилище именованных значений генераторов: KEY_NAME обязателен, LAST_VALUE допускает NULL. DEFAULT для обоих столбцов отсутствует.

Структура согласуется с ранее изученной процедурой dbo.up_get_id, которая ищет строку по KEY_NAME и обновляет LAST_VALUE либо создаёт новую строку. Однако по одной структуре нельзя определить фактически зарегистрированные ключи, их назначение или соответствие первичным ключам целевых таблиц.

Следующий шаг: получить фактические строки dbo.ID_VALUES в режиме только чтения. По именам KEY_NAME проверить наличие генераторов для FIAC_* и ADR_*; значения LAST_VALUE использовать только для анализа, не изменять.


#### 5.7.7. Фактические записи dbo.ID_VALUES

Пользователь выполнил read-only выборку всех строк dbo.ID_VALUES. В результате присутствуют пять ключей, совпадающих с именами первичных ключей пяти прикладных адресных таблиц:

| KEY_NAME | LAST_VALUE |
|---|---:|
| ADR_OBLAST | 946 |
| ADR_REGION | 2824 |
| ADR_GOROD | 406415 |
| ADR_PLAN_ELEMENT | 132257 |
| ADR_STREET | 1586063 |

Это подтверждает, что в хранилище генераторов зарегистрированы отдельные именованные последовательности для пяти ADR-таблиц. Совпадение имён с таблицами, вместе с реализацией dbo.up_get_id, является сильным свидетельством штатного механизма выдачи внутренних PK для этих таблиц. Однако фактический вызов up_get_id приложением при вставке каждой таблицы ещё не проверен.

В полученной выборке нет явных ключей FIAC_ADDROBJ, FIAC_DADDROBJ, FIAC_CENTERST, FIAC_CURENTST, FIAC_OPERSTAT, FIAC_PARAMTYPES и FIAC_SOCRBASE. Это не доказывает отсутствия другого механизма генерации PK для FIAC-таблиц.

Также присутствуют две необычные строки: KEY_NAME пустой, LAST_VALUE = 197; KEY_NAME = '0', LAST_VALUE = 50. Их назначение не установлено, удалять или изменять их нельзя.

Следующий шаг: read-only сопоставить LAST_VALUE пяти ADR-генераторов с MAX соответствующих PK в таблицах. Это позволит выявить возможное отставание/опережение счётчиков, но само по себе не докажет способ вызова генератора приложением.


#### 5.7.8. Сверка генераторов ADR с максимальными PK

Пользователь выполнил read-only сопоставление LAST_VALUE в dbo.ID_VALUES с MAX первичного ключа каждой из пяти ADR-таблиц. Для всех пяти пар значения совпали:

| Таблица / KEY_NAME | GENERATOR_LAST_VALUE | TABLE_MAX_ID | Результат |
|---|---:|---:|---|
| ADR_OBLAST | 946 | 946 | OK |
| ADR_REGION | 2824 | 2824 | OK |
| ADR_GOROD | 406415 | 406415 | OK |
| ADR_PLAN_ELEMENT | 132257 | 132257 | OK |
| ADR_STREET | 1586063 | 1586063 | OK |

На момент проверки генераторы не отстают от максимальных существующих PK. Результат согласуется с логикой dbo.up_get_id: при обычном вызове с @Shift = 1 процедура увеличивает LAST_VALUE на единицу и возвращает предыдущее значение плюс один. Например, при неизменном состоянии ADR_STREET следующий выданный ID был бы 1586064. Сам вызов процедуры не выполнялся, генераторы не изменялись.

Совпадение значений подтверждает согласованность текущего состояния счётчиков и таблиц, но не доказывает, что приложение во всех сценариях вставки использует именно dbo.up_get_id. До реализации импорта необходимо проверить фактические вызовы процедуры и права/контекст выполнения отдельного подключения.


#### 5.7.9. Поиск SQL-модулей, одновременно использующих up_get_id и адресные таблицы

Пользователь выполнил read-only поиск в sys.sql_modules/sys.objects. Условие требовало, чтобы текст определения SQL-модуля содержал dbo.up_get_id (поиск по подстроке up_get_id) и хотя бы одно из имён ADR_OBLAST, ADR_REGION, ADR_GOROD, ADR_PLAN_ELEMENT, ADR_STREET, FIAC_ADDROBJ или FIAC_DADDROBJ.

Результат пустой: среди доступных определений SQL-модулей не найдено объектов, в которых одновременно упоминаются вызов up_get_id и перечисленные адресные таблицы.

Это не доказывает, что приложение не использует up_get_id для генерации адресных PK. Вызов может выполняться из клиентского кода, через динамический SQL, обобщённый слой доступа к данным или модуль, который не содержит имён целевых таблиц. Поиск также не охватывает исходный код клиентского приложения и внешние компоненты.

Следующий шаг: отдельно найти все SQL-модули, в определениях которых упоминаются имена целевых ADR_* и FIAC_* таблиц, независимо от up_get_id. Это поможет обнаружить связанные процедуры, представления и триггеры и понять, есть ли в SQL Server прикладная логика записи/обработки этих таблиц.


#### 5.7.10. Поиск SQL-модулей, связанных с адресными таблицами

Пользователь выполнил read-only поиск в sys.sql_modules/sys.objects по определениям процедур, функций, представлений и триггеров, содержащим имена целевых ADR_* и FIAC_* таблиц. В запрос также включались диагностические признаки INSERT, UPDATE, DELETE и up_get_id.

Результат пустой: в доступных определениях SQL-модулей не найдено объектов, явно упоминающих целевые адресные таблицы.

Это означает, что дальнейший поиск логики работы с адресными таблицами нельзя ограничивать хранимыми SQL-модулями. Возможные источники: клиентское приложение Medialog, внешний компонент, динамический SQL, ORM/универсальный слой доступа к данным или SQL-модули, обращающиеся к таблицам через косвенные имена. Пустой результат не доказывает отсутствия операций записи в базе.

Следующий этап аудита: изучить системные и инфраструктурные таблицы с префиксами SYS_, RM_, RES_ и RS_, чтобы определить, содержат ли они метаданные сущностей, полей, связей, ключей и механизмов генерации идентификаторов.


#### 5.7.11. Метаданные адресных таблиц в RM_TABLES и RM_FIELDS

Пользователь дополнительно выполнил выборки из `[medialog].[dbo].[RM_TABLES]` и `[medialog].[dbo].[RM_FIELDS]`.

В первых строках `RM_TABLES` обнаружены записи схемы обмена с `RM_SCHEMES_ID = 1`:

| RM_TABLES_ID | TABLE_NAME | KEY_FIELDS | IN_TABLE_NAME | IN_KEY_FIELDS | IS_VIEW | IS_KEY_SYNCHRO | IN_ALLOW_ADD | IN_ALLOW_MODIFY | IN_ALLOW_DELETE |
|---:|---|---|---|---|---:|---:|---:|---:|---:|
| 3398 | ADR_GOROD | ADR_GOROD_ID | ADR_GOROD | ADR_GOROD_ID | 0 | 1 | 1 | 1 | 1 |
| 3399 | ADR_OBLAST | ADR_OBLAST_ID | ADR_OBLAST | ADR_OBLAST_ID | 0 | 1 | 1 | 1 | 1 |
| 3400 | ADR_REGION | ADR_REGION_ID | ADR_REGION | ADR_REGION_ID | 0 | 1 | 1 | 1 | 1 |
| 3401 | ADR_STREET | ADR_STREET_ID | ADR_STREET | ADR_STREET_ID | 0 | 1 | 1 | 1 | 1 |

Для всех четырёх записей `IS_MAIN = 0`, `IS_VIEW = 0`, `IS_KEY_SYNCHRO = 1`. Входящая таблица и входной ключ совпадают с основной таблицей и её ключом. Флаги `IN_ALLOW_ADD`, `IN_ALLOW_MODIFY`, `IN_ALLOW_DELETE` равны 1. Это подтверждает, что перечисленные таблицы включены в метаданные механизма обмена Medialog и что конфигурация входящего обмена разрешает эти три вида операций. Это описание настроек, а не доказательство фактического выполнения операций или пригодности механизма для импорта ГАР.

В присланном фрагменте первых 20 строк `RM_TABLES` запись `ADR_PLAN_ELEMENT` не показана. Нельзя заключать, что она отсутствует в RM_TABLES: для этого нужна адресная выборка по имени таблицы.

По `RM_FIELDS` для `RM_TABLES_ID = 3398` (ADR_GOROD) показаны поля:
`ADR_GOROD_ID`, `NAME`, `CODE`, `SOCR`, `INDEKS`, `NO_STREET`, `ADR_OBLAST_ID`, `ADR_REGION_ID`, KRN-поля создания/изменения, `KRN_CREATE_DATABASE_ID`, `KRN_MODIFY_DATABASE_ID`, `KRN_GUID`.
Для `RM_TABLES_ID = 3399` (ADR_OBLAST) в начале результата показаны `ADR_OBLAST_ID`, `NAME`, `SOCR`, `CODE`, `INDEKS`.

В отображённых строках `RM_FIELDS` значения `USE_FIELD = 0`, `USE_CONST_ADD = 0`, `USE_CONST_UPDATE = 0`, `USE_CONST_SEARCH = 0`; `IS_REQUIRED = 1` только у ключевого поля каждой из двух показанных таблиц. Семантика `USE_FIELD` и влияние этих флагов на конкретные операции обмена пока не установлены, поэтому делать вывод об отключении полей нельзя.

Предыдущая широкая выборка с JOIN всех `RM_SCHEMES` и `RM_TABLES` вернула более 1000 строк, поскольку охватывала все схемы/таблицы. Для дальнейшего аудита следует выбирать только нужные строки по `TABLE_NAME`, а поля получать по соответствующим `RM_TABLES_ID`.

**Вывод:** RM_SCHEMES/RM_TABLES/RM_FIELDS содержат отдельные метаданные обмена для части прикладных адресных таблиц. Это новая перспективная ветка исследования штатного механизма Medialog. Перед решением об использовании этого механизма нужно изучить полные настройки адресных таблиц, поля, связи из RM_LINKS и код/процедуры, которые интерпретируют эти метаданные. Пока загрузчик не должен запускать обмен, менять RM_* или разрешать удаление адресных строк.

Следующий шаг: получить полную конфигурацию `RM_TABLES` и все поля `RM_FIELDS` только для пяти адресных таблиц `ADR_OBLAST`, `ADR_REGION`, `ADR_GOROD`, `ADR_PLAN_ELEMENT`, `ADR_STREET`.


#### 5.7.12. Полная выборка RM_TABLES/RM_FIELDS для пяти адресных таблиц

Пользователь выполнил выборку пяти имён таблиц с LEFT JOIN к RM_FIELDS. Результат содержит конфигурации для двух схем обмена: `RM_SCHEMES_ID = 1` и `RM_SCHEMES_ID = 2`.

В обеих схемах присутствуют четыре таблицы: `ADR_GOROD`, `ADR_OBLAST`, `ADR_REGION`, `ADR_STREET`. Для каждой из них `TABLE_NAME = IN_TABLE_NAME`, а `KEY_FIELDS = IN_KEY_FIELDS` и совпадает с соответствующим локальным PK:
- ADR_GOROD: `ADR_GOROD_ID`
- ADR_OBLAST: `ADR_OBLAST_ID`
- ADR_REGION: `ADR_REGION_ID`
- ADR_STREET: `ADR_STREET_ID`

Во всех восьми конфигурациях (четыре таблицы × две схемы) значения одинаковы:
- `IS_MAIN = 0`, `IS_VIEW = 0`, `IS_KEY_SYNCHRO = 1`;
- `IN_ALLOW_ADD = 1`, `IN_ALLOW_MODIFY = 1`, `IN_ALLOW_DELETE = 1`;
- `FILTER`, `CHANGE_FILTER`, `AUTO_FILTER` равны NULL;
- `PARENT_CHANGE_FILTER = 0`, `SYSTEM_CHANGE_FILTER = 1`.

Для каждой из четырёх таблиц в обеих схемах перечислены поля с одинаковыми именами локально и на входе. Набор полей:
- ADR_GOROD: ключ, NAME, CODE, SOCR, INDEKS, NO_STREET, ADR_OBLAST_ID, ADR_REGION_ID и KRN-поля;
- ADR_OBLAST: ключ, NAME, SOCR, CODE, INDEKS и KRN-поля;
- ADR_REGION: ключ, NAME, SOCR, CODE, INDEKS, ADR_OBLAST_ID и KRN-поля;
- ADR_STREET: ключ, NAME, SOCR, CODE, INDEKS, ADR_GOROD_ID и KRN-поля.

Во всех переданных строках `RM_FIELDS` для этих таблиц и обеих схем:
- `USE_FIELD = 0`;
- `USE_CONST_ADD = 0`, `USE_CONST_UPDATE = 0`, `USE_CONST_SEARCH = 0`;
- `CONST_VALUE` пуст;
- `SQL_SCRIPT` равен NULL.
У ключевого поля каждой таблицы `IS_REQUIRED = 1`; у остальных перечисленных полей `IS_REQUIRED = 0`.

Семантика `USE_FIELD = 0` в реализации механизма обмена пока не установлена. Нельзя на основании одного этого флага заключать, что поле исключено из обмена. Аналогично, `IS_REQUIRED` здесь является флагом метаданных RM_FIELDS, его поведение при импорте ещё не исследовано.

**ADR_PLAN_ELEMENT:** в результате адресной выборки по пяти именам отсутствуют строки как для `RM_SCHEMES_ID = 1`, так и для `RM_SCHEMES_ID = 2`. Следовательно, в этих двух найденных конфигурациях RM_TABLES таблица ADR_PLAN_ELEMENT не зарегистрирована. Это не доказывает отсутствия её в других схемах или в других механизмах приложения.

**Вывод:** в двух схемах обмена Medialog описана синхронизация четырёх адресных таблиц по их внутренним PK, с одинаковыми именами входных/локальных таблиц и полей, без заданных в этих строках констант и SQL_SCRIPT. Удаление разрешено конфигурацией, но с учётом ранее исследованных DELETE-триггеров и прикладных ссылок загрузчик не должен автоматически выполнять удаления. Конфигурация RM сама по себе не доказывает, что её можно безопасно использовать как API импорта ГАР.

Следующий шаг: изучить записи `RM_LINKS`, связанные с RM_TABLES_ID 3398–3401 и 3938–3941, чтобы выяснить, как метаданные описывают родительские связи адресных таблиц. Также необходимо получить названия/назначение схем 1 и 2 и найти код, который интерпретирует `USE_FIELD` и выполняет входящий обмен.


#### 5.7.13. Связи адресных таблиц в RM_LINKS

Пользователь выполнил выборку `RM_LINKS` для адресных таблиц двух схем обмена, а также строк, ссылающихся на эти адресные таблицы как на MASTER_TABLE.

**Связи внутри адресной иерархии, схема 1:**
- `ADR_GOROD` (RM_TABLES_ID 3398) -> `ADR_OBLAST` (3399), поле `ADR_OBLAST_ID`;
- `ADR_GOROD` (3398) -> `ADR_REGION` (3400), поле `ADR_REGION_ID`;
- `ADR_REGION` (3400) -> `ADR_OBLAST` (3399), поле `ADR_OBLAST_ID`;
- `ADR_STREET` (3401) -> `ADR_GOROD` (3398), поле `ADR_GOROD_ID`.

**Связи внутри адресной иерархии, схема 2:**
- `ADR_GOROD` (RM_TABLES_ID 3938) -> `ADR_OBLAST` (3939), поле `ADR_OBLAST_ID`;
- `ADR_GOROD` (3938) -> `ADR_REGION` (3940), поле `ADR_REGION_ID`;
- `ADR_REGION` (3940) -> `ADR_OBLAST` (3939), поле `ADR_OBLAST_ID`;
- `ADR_STREET` (3941) -> `ADR_GOROD` (3938), поле `ADR_GOROD_ID`.

Во всех этих строках `IS_MASTER_DETAIL = 0`.

**Служебные связи KRN-полей** повторяются для таблиц обеих схем:
- `KRN_CREATE_USER_ID` и `KRN_MODIFY_USER_ID` связаны с `MEDECINS`;
- `KRN_CREATE_DATABASE_ID` и `KRN_MODIFY_DATABASE_ID` связаны с `RM_DATABASES`.
В схеме 1 использованы RM_TABLES_ID 3842 (MEDECINS) и 3915 (RM_DATABASES), в схеме 2 — 4382 и 4455 соответственно.

**Потребители адресных справочников** также представлены в RM_LINKS:
- `DATA_ADDR_WORKPL_CHANGE` ссылается на ADR_GOROD, ADR_REGION и ADR_STREET;
- `DATA_EST_CERT_ADR` ссылается на ADR_OBLAST;
- `PATIENTS` ссылается на ADR_GOROD, ADR_OBLAST, ADR_REGION и ADR_STREET.
Эти связи показаны для обеих схем обмена. В результате выборки присутствуют соответствующие строки с RM_TABLES_ID потребителей 3438/3978, 3532/4072 и 3884/4424.

**Вывод:** RM_LINKS подтверждает одинаковую модель адресной иерархии в схемах 1 и 2. Для импорта новые/обновляемые записи должны обрабатываться в порядке родительских зависимостей: сначала ADR_OBLAST, затем ADR_REGION, затем ADR_GOROD, затем ADR_STREET. У ADR_GOROD имеются две отдельные ссылки на область и район; их нельзя сводить к одной связи. Это порядок, выведенный из зарегистрированных связей, а не утверждение о допустимости прямой загрузки из конкретных файлов ГАР.

RM_LINKS также подтверждает наличие зарегистрированных прикладных потребителей адресных таблиц. Это согласуется с ранее изученными DELETE-триггерами, но список RM_LINKS не следует считать исчерпывающим перечнем всех ссылок в базе. Автоматическое удаление/пересоздание адресных записей загрузчиком не допускается без отдельного анализа зависимостей и миграции ссылок.

Следующий шаг: получить определения схем обмена 1 и 2 из RM_SCHEMES и выяснить, какие базы/транспорты/режимы за ними закреплены. После этого отдельно исследовать реализацию входящего обмена и семантику флагов RM_FIELDS.


#### 5.7.14. Настройки зеркальных схем RM_SCHEMES

Пользователь выполнил выборку `RM_SCHEMES` для `RM_SCHEMES_ID IN (1, 2)`.

**Схема 1 — `CENTER-LOCAL`:**
- `OUT_DATABASE_ID = 2`;
- `IN_DATABASE_ID = 1`;
- `IN_DIR = D:\\NET\\RM_PACKETS\\CENTER-GB5`;
- `IN_PROCESSED_DIR = D:\\NET\\RM_PACKETS\\CENTER-GB5\\PROCESSED`;
- `IN_ERROR_DIR = D:\\NET\\RM_PACKETS\\CENTER-GB5\\ERRORS`;
- `ENABLED = 1`;
- `RPL_IMPL_VERSION = 1`;
- `BACK_SCHEME_NAME = LOCAL-CENTER`.

**Схема 2 — `LOCAL-CENTER`:**
- `OUT_DATABASE_ID = 1`;
- `OUT_DIR = D:\\NET\\RM_PACKETS\\GB5-CENTER`;
- `IN_DATABASE_ID = 2`;
- `ENABLED = 1`;
- `RPL_IMPL_VERSION = 1`;
- `BACK_SCHEME_NAME = CENTER-LOCAL`.

В обеих строках `RM_MIRROR_SCHEMES_ID` и `MIRROR_TRANSPORT` равны NULL. У схемы 2 входные каталоги не заполнены; у схемы 1 исходящий каталог не заполнен. `USE_BROADCAST_QUERY = 1` у обеих схем. Поля проверки версии БД и сообщения о несовпадении версии NULL.

**Вывод:** записи образуют взаимно связанные конфигурации с обратными значениями `OUT_DATABASE_ID` и `IN_DATABASE_ID`, а `BACK_SCHEME_NAME` указывает на парную схему. Это согласуется с зеркальным обменом между базами с ID 1 и 2. Обе схемы включены и используют `RPL_IMPL_VERSION = 1`.

По одним именам схем и числовым ID нельзя достоверно определить реальные экземпляры/назначение баз ID 1 и 2. Для этого требуется изучить соответствующие строки `RM_DATABASES`. Наличие путей каталогов подтверждает файловые каталоги входящих/исходящих пакетов в конфигурации, но не раскрывает формат пакетов и алгоритм их применения. Пустое значение `MIRROR_TRANSPORT` само по себе не доказывает отсутствие транспорта: реализация может определяться версией/кодом обмена.

Следующий шаг — прочитать записи `RM_DATABASES` с ID 1 и 2, чтобы установить, какие базы соответствуют LOCAL и CENTER.


#### 5.7.15. Назначение баз RM_DATABASES

Пользователь выполнил выборку `RM_DATABASES` для ID 1 и 2.

- `RM_DATABASES_ID = 1`, `DBNAME = PMT`, `IS_LOCAL = 1`, `IS_CENTRAL = 0`, `FORBID_MODIFICATION = 0`.
- `RM_DATABASES_ID = 2`, `DBNAME = CENTER`, `IS_LOCAL = 0`, `IS_CENTRAL = 1`, `FORBID_MODIFICATION = 0`.

Таким образом, назначение сторон зеркального обмена подтверждено записями RM_DATABASES:
- `CENTER-LOCAL` (RM_SCHEMES_ID 1): `OUT_DATABASE_ID = 2` (CENTER), `IN_DATABASE_ID = 1` (PMT). Входящие пакеты размещаются в `D:\\NET\\RM_PACKETS\\CENTER-GB5`.
- `LOCAL-CENTER` (RM_SCHEMES_ID 2): `OUT_DATABASE_ID = 1` (PMT), `IN_DATABASE_ID = 2` (CENTER). Исходящие пакеты размещаются в `D:\\NET\\RM_PACKETS\\GB5-CENTER`.

Следовательно, схема CENTER-LOCAL направляет изменения из центральной базы CENTER в локальную PMT, а LOCAL-CENTER — из PMT в CENTER. Обе записи RM_DATABASES имеют `FORBID_MODIFICATION = 0`; это лишь значение соответствующего флага, не доказательство безопасности произвольного внешнего импорта.

У записи CENTER поле `CONNECTION_PARAMS` содержит только строки `DATABASE NAME=` и `SERVER NAME=` без значений в предоставленном результате. По этим данным нельзя установить фактический сервер/имя базы подключения. Поля WEB_SERVICE и SCHEME_NAME у обеих записей NULL.

**Практический вывод:** назначение локальной и центральной сторон теперь подтверждено. Однако конфигурация RM_SCHEMES/RM_TABLES/RM_FIELDS/RM_LINKS сама по себе ещё не доказывает, что штатный репликатор подходит для загрузки внешних данных ГАР. Следующий этап — найти реализацию формирования/приёма пакетов и обработчики импорта, а также выяснить, как RM_FIELDS.USE_FIELD и параметры IN_ALLOW_ADD/IN_ALLOW_MODIFY/IN_ALLOW_DELETE интерпретируются фактическим кодом.


#### 5.7.16. Поиск SQL-модулей, связанных с конфигурацией репликации

Пользователь выполнил поиск модулей SQL Server, в определениях которых встречаются как минимум две из таблиц `RM_SCHEMES`, `RM_TABLES`, `RM_FIELDS`, `RM_PACKETS`, `RM_LINKS`.

Найдено восемь объектов:

| Объект | Тип | Найденные упоминания |
|---|---|---|
| `dbo.spSendPatientEMKQuery` | процедура | RM_SCHEMES, RM_TABLES |
| `dbo.spSendPatientQuery` | процедура | RM_SCHEMES, RM_TABLES |
| `dbo.tD_RM_SCHEMES` | триггер | RM_SCHEMES, RM_TABLES, RM_PACKETS |
| `dbo.tD_RM_TABLES` | триггер | RM_TABLES, RM_FIELDS, RM_LINKS |
| `dbo.tI_RM_FIELDS` | триггер | RM_TABLES, RM_FIELDS |
| `dbo.tI_RM_LINKS` | триггер | RM_TABLES, RM_LINKS |
| `dbo.tI_RM_PACKETS` | триггер | RM_SCHEMES, RM_PACKETS |
| `dbo.tI_RM_TABLES` | триггер | RM_SCHEMES, RM_TABLES |

**Ограничение результата:** выборка показывает только совпадения текстов в доступных SQL-модулях. Она не доказывает, что найденные триггеры/процедуры реализуют формирование и применение адресных пакетов. В частности, две найденные процедуры явно относятся к отправке запросов пациентов по названиям, но их назначение нужно подтверждать телом. Среди результатов нет объекта, который по одному только списку можно уверенно назвать обработчиком входящих пакетов или универсальным движком репликации.

Следующий шаг — изучить определения триггеров конфигурационных таблиц, начиная с `dbo.tI_RM_TABLES`, чтобы понять, что происходит при добавлении записи конфигурации таблицы в схему обмена.


#### 5.7.17. Исключение механизма репликации из области загрузчика

Пользователь уточнил архитектурное ограничение проекта: в рабочем сценарии используется одна база данных, и базы/схемы репликации Medialog не нужны загрузчику ФИАС/ГАР. Следовательно, `RM_SCHEMES`, `RM_TABLES`, `RM_FIELDS`, `RM_LINKS`, `RM_PACKETS` и связанные с ними триггеры не рассматриваются как механизм импорта ГАР и дальнейшее исследование репликации прекращается.

Предыдущие результаты по RM-таблицам остаются наблюдениями о наличии конфигурации в выгрузке БД, но не являются архитектурным требованием к приложению. Загрузчик должен работать непосредственно с целевыми адресными таблицами и справочниками одной базы `medialog`, не создавать и не изменять конфигурации репликации.

Запрос определения `dbo.tI_RM_TABLES` вернул NULL. Это не трактуется как отсутствие триггера или доказательство его состояния: результат определения не был получен, а дальнейшее изучение этого объекта не требуется в рамках текущей задачи.

Дальнейший аудит сосредоточить на данных и структуре целевых таблиц `FIAC_*` и `ADR_*`, устойчивом сопоставлении внешних идентификаторов ГАР, механизме генерации внутренних ключей и безопасном сценарии добавления/обновления записей без удаления существующих адресов.


#### 5.7.18. Фактическая заполненность адресных таблиц и назначение FM_ADR

Пользователь выполнил подсчёт строк в целевых таблицах. Получены следующие значения на момент проверки:

| Таблица | Строк |
|---|---:|
| `ADR_GOROD` | 406 415 |
| `ADR_OBLAST` | 946 |
| `ADR_PLAN_ELEMENT` | 132 257 |
| `ADR_REGION` | 2 824 |
| `ADR_STREET` | 1 586 063 |
| `FIAC_ADDROBJ` | 1 643 611 |
| `FIAC_CENTERST` | 5 |
| `FIAC_CURENTST` | 100 |
| `FIAC_DADDROBJ` | 0 |
| `FIAC_OPERSTAT` | 27 |
| `FIAC_PARAMTYPES` | 20 |
| `FIAC_SOCRBASE` | 738 |
| `FM_ADR` | 20 |

Пользователь уточнил назначение `FM_ADR`: это таблица адресов компаний. Поэтому её нельзя описывать как универсальный набор пользовательских адресов. Это прикладные адресные записи компаний, и загрузчик не должен изменять или удалять их в рамках обновления адресных справочников.

**Наблюдения по заполненности:**
- `FIAC_ADDROBJ` содержит 1 643 611 строк; `ADR_*` также существенно заполнены.
- `FIAC_DADDROBJ` на момент проверки пуста.
- Небольшие справочники `FIAC_CENTERST`, `FIAC_CURENTST`, `FIAC_OPERSTAT`, `FIAC_PARAMTYPES`, `FIAC_SOCRBASE` заполнены.
- `FM_ADR` содержит 20 адресов компаний.

Эти значения являются снимком на момент выполнения запроса и могут изменяться. Сами количества не доказывают полноту, актуальность или корректность сопоставления между FIAC и ADR.

**Архитектурное ограничение:** `FM_ADR` является потребителем адресного справочника в прикладном контуре компаний. Загрузчик обновляет справочники, сохраняя внутренние ключи и связи, и не выполняет массовую перезапись/удаление строк `FM_ADR`. Нужно отдельно проверить поля `FM_ADR` и фактические ссылки на `ADR_*`, чтобы спроектировать сохранение ссылочной целостности при обновлении справочников.


#### 5.7.19. Структура FM_ADR и связи адресов компаний

Пользователь подтвердил, что `FM_ADR` хранит адреса компаний. В фактической базе у таблицы обнаружены следующие поля:

| Поле | Тип | NULL | Назначение на текущем этапе |
|---|---|---|---|
| `FM_ADR_ID` | INT | Нет | Внутренний ключ |
| `CODE` | VARCHAR(20) | Нет | Код адреса; семантика требует проверки |
| `ADR` | TEXT | Нет | Текстовое представление адреса |
| `IND` | VARCHAR(15) | Да | Индекс |
| `VILLE` | VARCHAR(100) | Да | Населённый пункт текстом |
| `COUNTRY` | VARCHAR(100) | Да | Страна текстом |
| `COUNTRY_ID` | INT | Да | Ссылка/идентификатор страны; таблица-справочник пока не установлена |
| `REGION_ID` | INT | Да | По ранее изученному триггеру `ADR_OBLAST` ссылается на `ADR_OBLAST_ID` |
| `TOWN_ID` | INT | Да | По триггеру `ADR_GOROD` ссылается на `ADR_GOROD_ID` |
| `STREET_ID` | INT | Да | По триггеру `ADR_STREET` ссылается на `ADR_STREET_ID` |
| `REGION_TEXT` | VARCHAR(100) | Да | Текстовое значение региона |
| `STREET_TEXT` | VARCHAR(100) | Да | Текстовое значение улицы |
| `DOM`, `KORPUS`, `STROENIE` | VARCHAR | Да | Компоненты здания |
| `POD_EZD`, `ETAG` | VARCHAR(10) | Да | Дополнительные компоненты адреса |
| `ADRES_NE_KLADR` | BIT | Да | Признак адреса вне KLADR; точную семантику проверить по данным/коду |
| `MANUAL_ADDRESS` | BIT | Да | Признак ручного адреса; точную семантику проверить по данным/коду |
| `ARCHIVE` | BIT | Да | Архивный признак |
| `CLINIC_COORDINATES` | VARCHAR(150) | Да | Координаты/текст координат |
| `AGE_GROUP` | INT | Да | Дополнительный атрибут |
| `NEARBY_TRANS_HUBS` | VARCHAR(4100) | Да | Дополнительный атрибут |
| `KRN_*` | служебные типы | Да | Аудит создания/изменения и GUID |

Таблица содержит одновременно структурированные ссылки на прикладные адресные справочники и текстовые компоненты адреса. Наличие `REGION_ID`, `TOWN_ID`, `STREET_ID` не означает, что все 20 записей обязательно имеют заполненные ссылки. Это требуется проверить на фактических строках.

**Ограничения для загрузчика:**
- `FM_ADR` не является целевой таблицей импорта ГАР. Это адреса компаний.
- Загрузчик не должен выполнять INSERT, UPDATE или DELETE в `FM_ADR`.
- При обновлении `ADR_OBLAST`, `ADR_GOROD`, `ADR_STREET` необходимо сохранять внутренние PK, чтобы существующие ссылки `FM_ADR.REGION_ID`, `FM_ADR.TOWN_ID`, `FM_ADR.STREET_ID` продолжали указывать на те же записи.
- Текстовые поля `ADR`, `VILLE`, `REGION_TEXT`, `STREET_TEXT` не следует автоматически перезаписывать при обновлении справочников.
- Семантика `COUNTRY_ID`, `CODE`, `ADRES_NE_KLADR` и `MANUAL_ADDRESS` пока не установлена.

Следующий шаг — прочитать 20 строк `FM_ADR` вместе с разрешёнными названиями из `ADR_OBLAST`, `ADR_GOROD` и `ADR_STREET`. Это позволит увидеть, какие ссылки реально используются, и какие адреса хранятся преимущественно текстом.


#### 5.7.20. Фактическая структура и заполненность FIAC_ADDROBJ

Пользователь выполнил три read-only проверки фактической таблицы `[medialog].[dbo].[FIAC_ADDROBJ]`.

**Проверка примеров (первые 20 строк по FIAC_ADDROBJ_ID):**
- Во всех 20 показанных строках `AOID` совпадает с `AOGUID`.
- `PREVID` и `NEXTID` в показанных строках NULL.
- `PARENTOBJID` заполнен не во всех строках.
- В отдельных строках `PREVID_INT` содержит ненулевое значение при NULL в `PREVID`.

Эти 20 строк являются иллюстрацией, а не самостоятельным доказательством для всей таблицы.

**Статистика по всей таблице на момент проверки:**

| Показатель | Значение |
|---|---:|
| Всего строк | 1 643 611 |
| AOID NULL | 0 |
| AOGUID NULL | 0 |
| AOID = AOGUID | 1 643 611 |
| AOID <> AOGUID | 0 |
| NULL PARENTOBJID | 148 340 |
| Заполнен PARENTOBJID | 1 495 271 |
| Заполнен PREVID | 0 |
| Заполнен NEXTID | 0 |
| PREVID_INT <> 0 | 315 824 |
| NEXTID_INT <> 0 | 2 208 |
| Различных AOID | 1 643 611 |
| Различных AOGUID | 1 643 611 |
| Различных OBJECTID | 1 643 611 |

**Подтверждённые выводы:**
1. В текущем снимке все строки имеют заполненные и уникальные `AOID`, `AOGUID` и `OBJECTID`; `AOID` и `AOGUID` совпадают во всех 1 643 611 строках.
2. Это сильное свидетельство, что `AOGUID` является пригодным кандидатом на внешний GUID-идентификатор объекта для сопоставления существующих строк. Перед реализацией необходимо подтвердить семантику на исходных данных ГАР и на нескольких выпусках.
3. Уникальность `OBJECTID` подтверждена только для текущего набора. Его стабильность между выпусками не проверена; не использовать его как единственный устойчивый ключ обновления без такой проверки.
4. `PARENTOBJID` заполнен у 1 495 271 строк, NULL у 148 340 строк.
5. Строковые `PREVID`/`NEXTID` полностью NULL, но числовые `PREVID_INT`/`NEXTID_INT` используются. Их смысл и соответствие полям/связям исходного ГАР ещё не установлены. Не заполнять и не пересчитывать их до отдельного исследования.
6. Нельзя считать `PARENTOBJID`, `PREVID_INT` и `NEXTID_INT` взаимозаменяемыми: это разные поля, а фактическое использование различается.

**Полная структура таблицы (48 столбцов) по фактической базе:**

| № | Столбец | Тип | NULL |
|---:|---|---|---|
| 1 | FIAC_ADDROBJ_ID | INT | Нет |
| 2 | ACTSTATUS | INT | Да |
| 3 | AOGUID | VARCHAR(36) | Да |
| 4 | AOID | VARCHAR(36) | Нет |
| 5 | AOLEVEL | INT | Да |
| 6 | AREACODE | VARCHAR(3) | Да |
| 7 | AUTOCODE | VARCHAR(1) | Да |
| 8 | CENTSTATUS | INT | Да |
| 9 | CITYCODE | VARCHAR(3) | Да |
| 10 | CODE | VARCHAR(17) | Да |
| 11 | CURRSTATUS | INT | Да |
| 12 | ENDDATE | DATETIME | Да |
| 13 | FORMALNAME | VARCHAR(120) | Да |
| 14 | IFNSFL | VARCHAR(4) | Да |
| 15 | IFNSUL | VARCHAR(4) | Да |
| 16 | NEXTID | VARCHAR(36) | Да |
| 17 | OFFNAME | VARCHAR(120) | Да |
| 18 | OKATO | VARCHAR(11) | Да |
| 19 | OKTMO | VARCHAR(11) | Да |
| 20 | OPERSTATUS | INT | Да |
| 21 | PARENTGUID | VARCHAR(36) | Да |
| 22 | PLACECODE | VARCHAR(3) | Да |
| 23 | PLAINCODE | VARCHAR(15) | Да |
| 24 | POSTALCODE | VARCHAR(6) | Да |
| 25 | PREVID | VARCHAR(36) | Да |
| 26 | REGIONCODE | VARCHAR(2) | Да |
| 27 | SHORTNAME | VARCHAR(10) | Да |
| 28 | STARTDATE | DATETIME | Да |
| 29 | STREETCODE | VARCHAR(4) | Да |
| 30 | TERRIFNSFL | VARCHAR(4) | Да |
| 31 | TERRIFNSUL | VARCHAR(4) | Да |
| 32 | UPDATEDATE | DATETIME | Да |
| 33 | CTARCODE | VARCHAR(3) | Да |
| 34 | EXTRCODE | VARCHAR(4) | Да |
| 35 | SEXTCODE | VARCHAR(3) | Да |
| 36 | NORMDOC | VARCHAR(36) | Да |
| 37 | KRN_CREATE_DATE | DATETIME | Да |
| 38 | KRN_CREATE_USER_ID | INT | Да |
| 39 | KRN_MODIFY_DATE | DATETIME | Да |
| 40 | KRN_MODIFY_USER_ID | INT | Да |
| 41 | KRN_CREATE_DATABASE_ID | INT | Да |
| 42 | KRN_MODIFY_DATABASE_ID | INT | Да |
| 43 | KRN_GUID | VARCHAR(36) | Да |
| 44 | PLANCODE | VARCHAR(4) | Да |
| 45 | OBJECTID | INT | Да |
| 46 | PARENTOBJID | INT | Да |
| 47 | PREVID_INT | INT | Да |
| 48 | NEXTID_INT | INT | Да |

**Важные различия типов:** `FIAC_ADDROBJ_ID` — внутренний PK Medialog; `OBJECTID` — числовой внешний идентификатор; `AOID`/`AOGUID` — строковые GUID-поля. Не смешивать эти идентификаторы. Структурная nullable-метка не означает, что NULL реально встречается: например, `AOGUID` и `OBJECTID` nullable по схеме, но в текущем снимке статистика показывает заполненные значения для всех строк.

**Кандидатные группы полей для дальнейшего сопоставления с ГАР:**
- идентификаторы: `AOID`, `AOGUID`, `OBJECTID`;
- иерархия: `PARENTGUID`, `PARENTOBJID`, `AOLEVEL`;
- названия и тип: `FORMALNAME`, `OFFNAME`, `SHORTNAME`;
- статусы: `ACTSTATUS`, `CURRSTATUS`, `CENTSTATUS`, `OPERSTATUS`;
- даты: `STARTDATE`, `ENDDATE`, `UPDATEDATE`;
- коды: `REGIONCODE`, `AREACODE`, `AUTOCODE`, `CITYCODE`, `PLACECODE`, `STREETCODE`, `PLANCODE`, `CTARCODE`, `EXTRCODE`, `SEXTCODE`, `PLAINCODE`, `POSTALCODE`, `OKATO`, `OKTMO`, `IFNSFL`, `IFNSUL`, `TERRIFNSFL`, `TERRIFNSUL`, `NORMDOC`.
- служебные поля Medialog: `FIAC_ADDROBJ_ID` и все `KRN_*`; их нельзя напрямую заполнять из XML ГАР или безусловно перезаписывать.

Наличие похожих названий полей ещё не подтверждает точное соответствие полям XML. Следующий этап аудита должен проверить фактические значения ключевых атрибутов и их распределение, а затем сверить их с конкретными полями и справочниками официального пакета ГАР. В частности, требуется выяснить соответствия статусов и уровней, а также назначение `PREVID_INT`/`NEXTID_INT`. До этого запись/обновление таблицы не реализовывать.


#### 5.7.21. Фактическое распределение уровней и статусов FIAC_ADDROBJ

Пользователь выполнил группировку всех строк `[medialog].[dbo].[FIAC_ADDROBJ]` по `AOLEVEL`, `ACTSTATUS`, `CURRSTATUS`, `CENTSTATUS` и `OPERSTATUS`. Всего в таблице 1 643 611 строк.

**AOLEVEL:**

| Значение | Строк |
|---:|---:|
| 1 | 96 |
| 2 | 1 999 |
| 3 | 2 995 |
| 4 | 19 528 |
| 5 | 6 435 |
| 6 | 182 193 |
| 7 | 187 998 |
| 8 | 1 237 537 |
| 14 | 107 |
| 15 | 3 138 |
| 16 | 1 585 |

В текущем наборе присутствуют 11 значений уровня: 1–8, 14, 15 и 16. Их точная семантика и соответствие уровням/типам ГАР ещё не подтверждены. Нельзя назначать типы ADR_* только по числовому значению без таблицы соответствия и проверки иерархии.

**Статусные поля:**

| Поле | Фактические значения |
|---|---|
| ACTSTATUS | NULL у всех 1 643 611 строк |
| CENTSTATUS | NULL у всех 1 643 611 строк |
| CURRSTATUS | 0 у всех 1 643 611 строк |
| OPERSTATUS | 0: 17 256; 1: 890 137; 10: 433 855; 20: 87 235; 21: 4; 23: 65; 30: 99 323; 31: 11 574; 40: 2 540; 42: 10 579; 50: 67 899; 51: 20 883; 52: 671; 60: 74; 61: 137; 70: 1 379 |

**Выводы и ограничения:**
1. `ACTSTATUS` и `CENTSTATUS` не содержат фактической информации в текущем снимке: все значения NULL.
2. `CURRSTATUS` не имеет вариативности: все значения равны 0. По этому полю нельзя классифицировать актуальность существующих записей.
3. `OPERSTATUS` содержит 16 различных значений и является единственным из четырёх проверенных статусных полей с выраженной вариативностью. Однако семантика каждого значения в старом справочнике пока не установлена. Нельзя автоматически приравнивать их к статусам ГАР без проверки источника и справочников.
4. Наличие значений `AOLEVEL` 14–16 наряду с 1–8 требует отдельного сопоставления с типами объектов и уровнями ГАР. Не считать, что все уровни 1–16 представлены или что числовые коды совпадают между форматами.
5. До определения таблиц соответствия не использовать эти поля для удаления, архивирования или исключения объектов из обновления.

Следующий диагностический шаг: изучить распределение `AOLEVEL` вместе с `SHORTNAME`, `FORMALNAME` и `OFFNAME`, чтобы увидеть, какие типы адресных объектов фактически представлены на каждом уровне. Это позволит сформировать проверяемую карту уровней, не делая выводов только по числам.


#### 5.7.22. Фактическое распределение SHORTNAME по AOLEVEL

Пользователь выполнил группировку [medialog].[dbo].[FIAC_ADDROBJ] по сочетанию AOLEVEL и SHORTNAME, с подсчётом строк и разнообразия FORMALNAME/OFFNAME.

**Подтверждённые наблюдения:**

1. В таблице представлены 11 значений AOLEVEL: 1–8, 14, 15 и 16. Для каждого уровня присутствует множество вариантов SHORTNAME; один числовой уровень не определяет единственный прикладной тип.
2. Уровень 1 содержит региональные типы: обл, Респ, край, АО, г, а также варианты написания и отдельные типы вроде округ и Аобл.
3. Уровни 2 и 3 содержат районные и муниципальные типы, в том числе р-н, м.р-н, г.о., м.о., вн.тер.г. Это показывает, что типы административно-территориальных и муниципальных образований перемешаны в наборе уровней и требуют отдельного сопоставления.
4. Уровни 4–6 содержат различные виды поселений и населённых пунктов. На уровне 6 встречаются д, с, п, х, ст-ца, аул, починок и другие варианты.
5. Уровень 7 содержит преимущественно территориальные образования, СНТ/ГСК, микрорайоны, местности и другие элементы. Однако встречаются и типы, похожие на адресные элементы более низкого уровня.
6. Уровень 8 содержит преимущественно улицы: ул — 938 782 строки, пер — 122 990, ул. — 53 032. Одновременно в нём присутствуют территории, проезды, линии, кварталы и другие типы.
7. Уровни 14–16 также содержат реальные объекты. На уровне 14 преобладают р-н (100 строк) и тер (7); на уровне 15 — снт (1 831), гск (721), тер (390) и другие; на уровне 16 преобладают ул (657), линия (329), проезд (291), ряды (131).
8. Во всех выведенных группах DISTINCT_OFFNAME = 0, то есть OFFNAME не заполнено. FORMALNAME заполнено и содержит разнообразные наименования. В текущем снимке OFFNAME нельзя считать источником альтернативного названия.
9. Для отдельных сочетаний AOLEVEL + SHORTNAME число различных FORMALNAME заметно меньше общего числа строк. Например, на уровне 8 для ул 938 782 строки и 112 703 различных названия. Само по себе повторение названий не означает дубли: для проверки нужны GUID/OBJECTID и иерархия.

**Архитектурные выводы:**

- AOLEVEL и SHORTNAME следует рассматривать совместно, но даже их сочетания недостаточно для окончательного распределения по ADR_OBLAST, ADR_REGION, ADR_GOROD, ADR_PLAN_ELEMENT и ADR_STREET.
- Нельзя классифицировать все объекты уровня 8 как улицы: внутри уровня есть и другие типы.
- Нельзя исключать уровни 14–16 из загрузки без выяснения их семантики и роли в адресной иерархии.
- Следующий источник для проверки сокращённых типов — справочник FIAC_SOCRBASE с полями LEVEL_, SCNAME, SOCRNAME, KOD_T_ST. Требуется сопоставить значения SHORTNAME со справочником и выяснить, что именно кодирует его поле LEVEL_.
- FORMALNAME является единственным фактически заполненным полем имени среди двух проверенных (FORMALNAME/OFFNAME), но правила переноса имени в ADR_*.NAME ещё требуют проверки.


#### 5.7.23. Сопоставление SHORTNAME с FIAC_SOCRBASE

Пользователь предоставил результат соединения типов объектов FIAC_ADDROBJ со справочником FIAC_SOCRBASE. В выборке присутствуют AOLEVEL, SHORTNAME, количество объектов, FIAC_SOCRBASE_ID, SOCR_LEVEL (поле LEVEL_ справочника), SCNAME, SOCRNAME и KOD_T_ST.

**Подтверждённые наблюдения по предоставленной части результата:**

1. Один SHORTNAME соответствует нескольким строкам FIAC_SOCRBASE с разными значениями LEVEL_. Например, для SHORTNAME «г» показаны записи справочника с LEVEL_ 1, 2, 3, 4, 5 и 6; для «п» — с LEVEL_ 2, 3, 4, 5, 6, 7, 8, 16 и 91; для «тер» — с LEVEL_ 2, 3, 4, 5, 6, 7, 8, 14, 15, 16, 65, 90 и 91.
2. Один и тот же SHORTNAME встречается на разных AOLEVEL. Например, «г» присутствует на AOLEVEL 1, 2, 5 и 6; «п» — на AOLEVEL 2, 5 и 6; «тер» — на AOLEVEL 5 и 6.
3. Значения LEVEL_ в FIAC_SOCRBASE не совпадают напрямую с AOLEVEL. В примерах один AOLEVEL соединяется сразу с несколькими LEVEL_ справочника. Поэтому использовать равенство AOLEVEL = FIAC_SOCRBASE.LEVEL_ как универсальное правило нельзя.
4. В справочнике есть строки с одинаковыми SCNAME/SOCRNAME, но разными LEVEL_ и FIAC_SOCRBASE_ID. Например, «АО» и «Город» представлены несколькими строками. Значит, SCNAME сам по себе не является уникальным ключом записи справочника.
5. В показанной части у ряда записей FIAC_SOCRBASE поле KOD_T_ST равно NULL, тогда как у других заполнено. Следовательно, KOD_T_ST нельзя считать обязательным заполненным идентификатором типа для всех строк справочника.
6. Наблюдаемые значения подтверждают, что FIAC_SOCRBASE содержит несколько классификационных срезов/вариантов типов. Точное назначение каждого LEVEL_ и правило выбора строки для объекта пока не установлены; нельзя заранее трактовать их как уровни ГАР или ADR_*.

**Вывод для загрузчика:** сопоставление по одному SHORTNAME небезопасно. До разработки таблицы соответствий необходимо отдельно исследовать структуру и распределение FIAC_SOCRBASE.LEVEL_, заполненность KOD_T_ST и связь этих значений с AOLEVEL и типами объектов. Не выбирать FIAC_SOCRBASE_ID автоматически по первому совпадению SCNAME.



#### 5.7.24. Распределение FIAC_SOCRBASE по LEVEL_ и заполненность KOD_T_ST

Пользователь выполнил группировку всех строк `[medialog].[dbo].[FIAC_SOCRBASE]` по `LEVEL_`. Для каждого уровня посчитаны количество строк, количество различных SCNAME, заполненность KOD_T_ST и количество различных заполненных KOD_T_ST.

**Распределение:**

| LEVEL_ | Строк | Различных SCNAME | KOD_T_ST заполнен | KOD_T_ST NULL | Различных KOD_T_ST |
|---:|---:|---:|---:|---:|---:|
| 0 | 1 | 1 | 1 | 0 | 1 |
| 1 | 14 | 14 | 14 | 0 | 14 |
| 2 | 12 | 12 | 1 | 11 | 1 |
| 3 | 14 | 14 | 13 | 1 | 13 |
| 4 | 21 | 21 | 17 | 4 | 17 |
| 5 | 21 | 21 | 2 | 19 | 2 |
| 6 | 88 | 88 | 68 | 20 | 67 |
| 7 | 149 | 149 | 100 | 49 | 99 |
| 8 | 113 | 113 | 12 | 101 | 12 |
| 9 | 12 | 12 | 11 | 1 | 11 |
| 13 | 1 | 1 | 0 | 1 | 0 |
| 14 | 2 | 2 | 0 | 2 | 0 |
| 15 | 10 | 10 | 0 | 10 | 0 |
| 16 | 71 | 71 | 0 | 71 | 0 |
| 17 | 1 | 1 | 1 | 0 | 1 |
| 18 | 12 | 12 | 12 | 0 | 12 |
| 19 | 11 | 11 | 11 | 0 | 11 |
| 21 | 4 | 4 | 4 | 0 | 4 |
| 35 | 6 | 6 | 6 | 0 | 6 |
| 65 | 92 | 92 | 92 | 0 | 92 |
| 75 | 1 | 1 | 1 | 0 | 1 |
| 90 | 10 | 10 | 10 | 0 | 10 |
| 91 | 72 | 72 | 72 | 0 | 71 |

**Подтверждённые наблюдения:**

1. В справочнике 738 строк, распределённых по 23 значениям LEVEL_. Набор значений разреженный: присутствуют 0–9, 13–19, 21, 35, 65, 75, 90 и 91.
2. Во всех группах количество различных SCNAME равно количеству строк. В пределах одного LEVEL_ значения SCNAME уникальны в текущем снимке. Это не делает SCNAME глобально уникальным: один и тот же SCNAME может встречаться на разных LEVEL_.
3. KOD_T_ST заполнен неравномерно. На LEVEL_ 2 заполнена 1 строка из 12; на LEVEL_ 5 — 2 из 21; на LEVEL_ 8 — 12 из 113.
4. На LEVEL_ 13, 14, 15 и 16 KOD_T_ST полностью NULL. Следовательно, KOD_T_ST не является универсально заполненным кодом типа.
5. На LEVEL_ 6 и 7 число различных KOD_T_ST меньше числа заполненных значений (67 против 68 и 99 против 100 соответственно). На LEVEL_ 91 также есть повтор: 72 заполненные строки дают 71 различное значение. Поэтому даже заполненный KOD_T_ST не гарантирует уникальность внутри LEVEL_.
6. На уровнях 0, 1, 3, 4, 9, 17, 18, 19, 21, 35, 65, 75 и 90 все или почти все строки имеют KOD_T_ST, однако это свойство нельзя распространять на остальные уровни.

**Вывод для загрузчика:** LEVEL_ нельзя считать прямым эквивалентом AOLEVEL, а KOD_T_ST нельзя использовать как обязательный или гарантированно уникальный ключ типа. В текущем снимке SCNAME уникален только в пределах конкретного LEVEL_. Для безопасного сопоставления требуется выяснить семантику самих значений LEVEL_ и связать конкретные записи справочника с фактическими типами объектов и их иерархией. До этого автоматический выбор строки FIAC_SOCRBASE по SCNAME, KOD_T_ST или одному LEVEL_ не реализовывать.


#### 5.7.25. Неоднозначность сопоставления по AOLEVEL + SHORTNAME

Пользователь выполнил read-only запрос, который сгруппировал фактически используемые сочетания `FIAC_ADDROBJ.AOLEVEL + SHORTNAME`, присоединил `FIAC_SOCRBASE` только по `SCNAME = SHORTNAME` и вывел группы, где число совпавших строк справочника не равно единице.

**Наблюдения по присланному результату:**

1. Все показанные сочетания имеют более одного совпадения в FIAC_SOCRBASE: от 2 до 13 строк. В присланном полном выводе групп с нулём совпадений не показано; это указывает, что используемые SHORTNAME представлены в справочнике, но не доказывает корректность выбора записи.
2. Примеры неоднозначности:
   - AOLEVEL 8, SHORTNAME «ул»: 4 строки справочника, 4 различных LEVEL_, 2 различных заполненных KOD_T_ST;
   - AOLEVEL 6, SHORTNAME «тер»: 13 строк, 13 LEVEL_, 8 различных заполненных KOD_T_ST;
   - AOLEVEL 7, SHORTNAME «тер.»: 2 строки и 2 LEVEL_, при этом заполнен один KOD_T_ST;
   - AOLEVEL 6, SHORTNAME «пл.р-н»: 3 строки и 3 LEVEL_, все KOD_T_ST NULL.
3. Для большинства сочетаний количество совпавших строк равно количеству различных LEVEL_. Это согласуется с предыдущим наблюдением, что SCNAME уникален внутри LEVEL_, но повторяется между уровнями.
4. Даже наличие заполненных KOD_T_ST не снимает неоднозначность: у одного SHORTNAME могут быть несколько разных кодов, а для части сочетаний код отсутствует полностью.
5. Условия соединения `SCNAME = SHORTNAME` недостаточно. Добавление одного лишь AOLEVEL также не помогает, поскольку в данном запросе AOLEVEL объекта не ограничивает LEVEL_ справочника, а универсальное равенство этих полей ранее не подтвердилось.

**Вывод для загрузчика:** нельзя выбирать FIAC_SOCRBASE_ID по первому совпадению SCNAME, по одному KOD_T_ST или по предположению `AOLEVEL = LEVEL_`. Справочник пока не даёт однозначного соответствия используемым типам FIAC_ADDROBJ. Следующий шаг исследования — посмотреть реальные строки справочника для часто используемого типа (например, SCNAME «ул») вместе с LEVEL_, SOCRNAME и KOD_T_ST, чтобы установить, чем отличаются варианты.


#### 5.7.26. Примеры вариантов FIAC_SOCRBASE для SCNAME «ул»

Пользователь выполнил выборку всех строк `[medialog].[dbo].[FIAC_SOCRBASE]` с `SCNAME = 'ул'`.

| FIAC_SOCRBASE_ID | LEVEL_ | SCNAME (отображение) | SOCRNAME | KOD_T_ST |
|---:|---:|---|---|---:|
| 188 | 7 | «ул» с пробелами справа | Улица | 729 |
| 647 | 8 | «ул» | Улица | NULL |
| 734 | 16 | «ул» | Улица | NULL |
| 388 | 91 | «ул» с пробелами справа | Улица | 9129 |

**Подтверждённые наблюдения:**

1. Для одного SCNAME «ул» существуют четыре записи с LEVEL_ 7, 8, 16 и 91.
2. Во всех четырёх строках SOCRNAME одинаково («Улица»). По отображаемому наименованию SOCRNAME выбрать запись нельзя.
3. KOD_T_ST заполнен только для LEVEL_ 7 (729) и LEVEL_ 91 (9129); для LEVEL_ 8 и 16 он NULL.
4. В двух строках SCNAME визуально содержит пробелы справа. При сравнении строк и построении нормализованных ключей необходимо учитывать пробелы, но удаление пробелов не устраняет неоднозначность между четырьмя строками.
5. Результат не устанавливает семантику LEVEL_ и не доказывает, какой FIAC_SOCRBASE_ID должен соответствовать объектам FIAC_ADDROBJ с AOLEVEL 8.

**Вывод:** одинаковые SCNAME и SOCRNAME могут иметь несколько записей справочника с разными LEVEL_ и KOD_T_ST. Нельзя выбирать строку по отображаемому названию или по факту наличия кода. Требуется выяснить назначение KOD_T_ST и происхождение разных классификационных уровней.


#### 5.7.27. Проверка KOD_T_ST для сокращения «ул»

Пользователь выполнил выборку строк `FIAC_SOCRBASE` с `KOD_T_ST IN (729, 9129)`. Получены две строки:

| KOD_T_ST | LEVEL_ | SCNAME | SOCRNAME | FIAC_SOCRBASE_ID |
|---:|---:|---|---|---:|
| 729 | 7 | ул | Улица | 188 |
| 9129 | 91 | ул | Улица | 388 |

**Подтверждённые наблюдения:**

1. В этой выборке значения KOD_T_ST 729 и 9129 каждое встречается в одной строке.
2. Оба кода относятся к одному SCNAME («ул») и SOCRNAME («Улица»), но к разным LEVEL_ (7 и 91) и разным FIAC_SOCRBASE_ID.
3. Это подтверждает, что KOD_T_ST различает как минимум эти два варианта записи для сокращения «ул». По двум значениям нельзя заключить, что KOD_T_ST является глобальным ключом, универсальным идентификатором типа или полным аналогом другого поля ГАР.
4. Для вариантов с LEVEL_ 8 и 16 KOD_T_ST остаётся NULL.

**Вывод:** KOD_T_ST может нести дополнительную классификационную информацию, но его семантика и соответствие полям ГАР пока не установлены. Использовать его как готовый ключ сопоставления без дальнейшего анализа нельзя.

#### 5.7.28. Пользовательский сценарий ввода адреса в Medialog и направление будущего интерфейса

Пользователь предоставил снимок формы «Адрес [новая запись]». На форме видны отдельные поля/элементы:

- Код;
- Страна;
- Регион;
- Населённый пункт;
- Улица;
- Индекс;
- флаг «Адрес отсутствует в КЛАДР»;
- дом, корпус, строение, подразделение «под.», этаж;
- координаты;
- автоматически отображаемая строка «Новый адрес»;
- флаг ручной корректировки адреса;
- текстовое поле «Адрес»;
- поле «Ближайшие транспортные узлы»;
- флаг «Архивная запись».

Пользователь считает текущий способ заполнения адреса неудобным. Зафиксировано продуктовое направление: позднее спроектировать собственную структуру адресных таблиц и отдельную форму выбора адреса, чтобы пользователь выбирал адрес из классификатора, а не заполнял длинную последовательность неудобных полей.

Это направление относится к будущему проектированию пользовательского интерфейса и прикладной модели адресов. Оно не является подтверждением прямого соответствия текущих полей формы конкретным таблицам или столбцам GAR. До отдельного этапа проектирования не менять структуру ADR_* и не начинать реализацию формы.


#### 5.7.29. Проверка прямого соответствия FIAC_ADDROBJ.AOLEVEL и FIAC_SOCRBASE.LEVEL_

Пользователь выполнил групповой запрос по всем сочетаниям `FIAC_ADDROBJ.AOLEVEL + SHORTNAME` с LEFT JOIN к `FIAC_SOCRBASE` по двум условиям:

- `FIAC_SOCRBASE.LEVEL_ = FIAC_ADDROBJ.AOLEVEL`;
- `LTRIM(RTRIM(FIAC_SOCRBASE.SCNAME)) = LTRIM(RTRIM(FIAC_ADDROBJ.SHORTNAME))`.

В предоставленном результате для каждого выведенного сочетания AOLEVEL + SHORTNAME:

- `MATCHED_COUNT = ADDROBJ_COUNT`;
- `NOT_MATCHED_COUNT = 0).

Это относится ко всем показанным уровням AOLEVEL: 1–8, 14, 15 и 16. В частности, сочетание AOLEVEL 8 / SHORTNAME «ул» сопоставилось без остатка; AOLEVEL 16 также имеет совпадения для всех показанных сокращений.

**Выводы:**

1. Прямое равенство `AOLEVEL = LEVEL_` вместе с нормализованным сравнением сокращения даёт полное покрытие показанных сочетаний FIAC_ADDROBJ в FIAC_SOCRBASE.
2. Это существенно сильнее предыдущей проверки только по SCNAME: использование уровня снимает наблюдавшуюся неоднозначность между одинаковыми сокращениями на разных LEVEL_.
3. Результат поддерживает использование пары `(AOLEVEL, нормализованный SHORTNAME)` для поиска соответствующей записи FIAC_SOCRBASE в текущей базе.
4. Запрос считает строки после JOIN, а не уникальные исходные объекты и не выводит число различных FIAC_SOCRBASE_ID. Равенство агрегированных счётчиков само по себе не является строгой проверкой уникальности на уровне каждой исходной строки. Нужна отдельная проверка отсутствия повторов нормализованного ключа `(LEVEL_, SCNAME)` в FIAC_SOCRBASE.
5. Это подтверждает согласованность двух старых таблиц Medialog на текущем снимке, но ещё не доказывает полное соответствие полей LEVEL и TYPENAME в исходных XML ГАР для всех исторических и текущих записей.

**Предварительное рабочее правило:** при сопоставлении существующих FIAC_ADDROBJ с FIAC_SOCRBASE использовать совместно AOLEVEL и SHORTNAME, предварительно нормализовав пробелы по краям. Не искать запись только по SHORTNAME. Окончательно закрепить правило после проверки уникальности нормализованной пары в FIAC_SOCRBASE.


#### 5.7.30. Уникальность нормализованной пары LEVEL_ + SCNAME

Пользователь выполнил проверку группировки `FIAC_SOCRBASE` по `LEVEL_` и `LTRIM(RTRIM(SCNAME))` с отбором групп, где `COUNT(*) > 1`. Запрос вернул пустой результат.

**Подтверждённый вывод:** в текущем снимке `FIAC_SOCRBASE` нет повторяющихся пар `(LEVEL_, нормализованный SCNAME)`. Следовательно, эта пара однозначно идентифицирует строку FIAC_SOCRBASE в текущем наборе данных (при условии сравнения SCNAME после удаления пробелов по краям).

Вместе с результатом предыдущей проверки это подтверждает рабочий способ поиска:
`FIAC_SOCRBASE.LEVEL_ = FIAC_ADDROBJ.AOLEVEL` и `LTRIM(RTRIM(FIAC_SOCRBASE.SCNAME)) = LTRIM(RTRIM(FIAC_ADDROBJ.SHORTNAME))`.

Ограничение: проверена уникальность в текущей базе Medialog. Перед загрузкой новых версий справочника аналогичную проверку следует включить в валидацию импортируемого набора. Это наблюдение не заменяет проверку соответствия исходных полей GAR.


#### 5.7.31. Содержимое FIAC_OPERSTAT

Пользователь предоставил результат `SELECT * FROM [medialog].[dbo].[FIAC_OPERSTAT] ORDER BY 1`. В таблице 27 строк. Основные поля: `FIAC_OPERSTAT_ID` (внутренний PK Medialog), `OPERSTATID` (код статуса), `NAME` (наименование), далее служебные KRN-поля.

Список кодов и наименований из результата:

| OPERSTATID | NAME |
|---:|---|
| 0 | Не определено |
| 1 | Инициация |
| 10 | Добавление |
| 20 | Изменение |
| 21 | Групповое Изменение |
| 23 | Редактирование протяжённых объектов |
| 24 | Групповое редактирование объектов |
| 25 | Размещение сведений о почтовых индексах на основании информации АО «Почта России» |
| 26 | Обновление справочника ОКТМО |
| 27 | Обновление справочника ОКАТО |
| 28 | Обновление справочника СОУН |
| 29 | Нормализация адресных параметров |
| 30 | Удаление |
| 31 | Удаление вследствие удаления вышестоящего объекта |
| 32 | Размещение сведений о кадастровых номерах на основании информации Росреестра |
| 40 | Присоединение адресного объекта (слияние) |
| 41 | Переподчинение вследствие слияния вышестоящего объекта |
| 42 | Прекращение существования вследствие присоединения |
| 43 | Создание нового адресного объекта в результате слияния |
| 50 | Переподчинение |
| 51 | Переподчинение вследствие переподчинения вышестоящего |
| 52 | Прекращение существования вследствие переподчинения |
| 53 | Переподчинение вследствие изм.состава род.объектов |
| 60 | Прекращение существования вследствие дробления |
| 61 | Создание нового адресного объекта в результате дробления |
| 70 | Восстановление прекратившего существование объекта |
| 71 | Внесение признака корректности объекта |

**Подтверждённые наблюдения:**

1. `OPERSTATID` содержит коды и описания операционных статусов/операций, включая добавление, изменение, удаление, переподчинение, слияние, дробление и специальные обновления сведений.
2. `FIAC_OPERSTAT_ID` является отдельным внутренним идентификатором строки Medialog; его нельзя путать с кодом `OPERSTATID`.
3. Значения `OPERSTATID` 0, 1, 10, 20, 21, 23, 30, 31, 40, 41, 42, 43, 50, 51, 52, 53, 60, 61 и 70 соответствуют кодам, ранее наблюдавшимся в распределении `FIAC_ADDROBJ.OPERSTATUS`. Наличие в справочнике дополнительных кодов 24–29, 32 и 71 ещё не доказывает, что они встречаются в FIAC_ADDROBJ.
4. Результат показывает значения справочника Medialog, но сам по себе не доказывает соответствие `OPERSTATID` конкретному полю/справочнику исходного пакета ГАР. Это требует отдельной проверки XML-источника и семантики полей.
5. Служебные KRN-поля не относятся к классификационному коду; их не следует заполнять данными ГАР или изменять в рамках импорта без отдельного анализа.

**Вывод:** FIAC_OPERSTAT хранит развернутый словарь кодов операционных статусов. Для дальнейшего анализа нужно сопоставить фактически используемые `FIAC_ADDROBJ.OPERSTATUS` с кодами справочника и затем отдельно проверить источник этих значений в ГАР.


#### 5.7.32. Фактическое использование FIAC_OPERSTAT в FIAC_ADDROBJ

Пользователь выполнил LEFT JOIN `FIAC_ADDROBJ.OPERSTATUS` к `FIAC_OPERSTAT.OPERSTATID`. Получены 16 используемых кодов; для каждого код найден в справочнике. Распределение:

| OPERSTATUS | Наименование | Количество объектов |
|---:|---|---:|
| 0 | Не определено | 17 256 |
| 1 | Инициация | 890 137 |
| 10 | Добавление | 433 855 |
| 20 | Изменение | 87 235 |
| 21 | Групповое Изменение | 4 |
| 23 | Редактирование протяжённых объектов | 65 |
| 30 | Удаление | 99 323 |
| 31 | Удаление вследствие удаления вышестоящего объекта | 11 574 |
| 40 | Присоединение адресного объекта (слияние) | 2 540 |
| 42 | Прекращение существования вследствие присоединения | 10 579 |
| 50 | Переподчинение | 67 899 |
| 51 | Переподчинение вследствие переподчинения вышестоящего | 20 883 |
| 52 | Прекращение существования вследствие переподчинения | 671 |
| 60 | Прекращение существования вследствие дробления | 74 |
| 61 | Создание нового адресного объекта в результате дробления | 137 |
| 70 | Восстановление прекратившего существование объекта | 1 379 |

**Подтверждённые выводы:**

1. Все 16 кодов OPERSTATUS, фактически используемых в FIAC_ADDROBJ, найдены в FIAC_OPERSTAT. В результате нет строк со статусом «НЕТ В СПРАВОЧНИКЕ».
2. Суммарное количество объектов в распределении составляет 1 643 611, что совпадает с ранее установленным количеством строк FIAC_ADDROBJ.
3. В текущем снимке FIAC_ADDROBJ не встречаются коды 41, 43, 53 и 71, а также специальные коды 24–29 и 32 из справочника FIAC_OPERSTAT. Это не означает, что такие операции не поддерживаются классификатором или не встречаются в других версиях данных.
4. Наибольшие группы имеют коды 1 (инициация) и 10 (добавление), далее 30 (удаление) и 20 (изменение).
5. Результат подтверждает целостность ссылки между используемыми значениями FIAC_ADDROBJ.OPERSTATUS и словарём FIAC_OPERSTAT.OPERSTATID. Он не доказывает прямое соответствие OPERSTATUS полю OPERTYPEID из XML ГАР.

**Вывод:** для импорта в старую модель Medialog код OPERSTATUS должен интерпретироваться через FIAC_OPERSTAT.OPERSTATID, но переносить туда OPERTYPEID без отдельного подтверждения семантики нельзя.


#### 5.7.33. Содержимое FIAC_CURENTST

Пользователь предоставил результат `SELECT * FROM [medialog].[dbo].[FIAC_CURENTST] ORDER BY 1`. В таблице 100 строк. Основные поля: `FIAC_CURENTST_ID` (внутренний PK Medialog), `CURENTSTID` (код состояния), `NAME` (наименование), далее служебные KRN-поля.

В справочнике присутствуют коды `CURENTSTID` от 0 до 99 включительно. Наименования по результату:

- `0` — «Актуальный»;
- `1`–`50`, а также `52`–`98` — «Исторический»;
- `51` — «Переподчиненный»;
- `99` — «Несуществующий».

**Подтверждённые наблюдения:**

1. В таблице ровно 100 строк, коды `CURENTSTID` покрывают непрерывный диапазон 0–99.
2. Внутренний ключ `FIAC_CURENTST_ID` отличается от внешнего кода `CURENTSTID`. В частности, в показанном наборе внутренний ключ последовательно на единицу больше кода: для `CURENTSTID = 0` внутренний ID равен 1, для `CURENTSTID = 99` — 100. Это наблюдение не следует превращать в правило генерации ключей.
3. Код 0 описан как «Актуальный», коды 1–50 и 52–98 — как «Исторический», код 51 — как «Переподчиненный», код 99 — как «Несуществующий».
4. В ранее проверенном распределении `FIAC_ADDROBJ.CURRSTATUS` все 1 643 611 строк имели значение 0. Следовательно, в текущем снимке все записи FIAC_ADDROBJ ссылаются на состояние «Актуальный» по словарю FIAC_CURENTST. Сами по себе эти данные не показывают, как в старой базе представлены исторические/переподчинённые/несуществующие объекты и почему значения CURRSTATUS остальных кодов не встречаются.
5. Справочник отражает состояния объектов старого ФИАС/Medialog. Прямое соответствие кодов `CURENTSTID` полям `ISACTUAL`, `ISACTIVE` или другим полям XML ГАР пока не подтверждено.
6. KRN-поля являются служебными метаданными Medialog и не должны заполняться данными ГАР.

**Вывод:** `FIAC_CURENTST` — словарь состояний адресного объекта с кодами 0–99. Для текущих строк `FIAC_ADDROBJ` фактически используется только код 0 («Актуальный»). Переносить в `CURRSTATUS` значения из ГАР без отдельной таблицы соответствия и проверки исторической семантики нельзя.


#### 5.7.34. Содержимое FIAC_CENTERST

Пользователь предоставил результат `SELECT * FROM [medialog].[dbo].[FIAC_CENTERST] ORDER BY 1`. В таблице 5 строк. Основные поля: `FIAC_CENTERST_ID` (внутренний PK Medialog), `CENTERSTID` (код признака), `NAME` (описание признака), далее служебные KRN-поля.

В показанном результате представлены следующие коды и видимые части наименований:

| CENTERSTID | Видимое наименование |
|---:|---|
| 0 | Объект не является центром административно-террито… |
| 1 | Объект является центром района |
| 2 | Объект является центром (столицей) региона |
| 3 | Объект является одновременно и центром района и це… |
| 4 | Центральный район, т.е. район, в котором находится… |

Дополнительная проверка через `LEN(NAME)` и разбиение текста на фрагменты показала, что значения для кодов 0, 3 и 4 имеют длину ровно 50 символов и заканчиваются на неполных фрагментах («административно-террито», «района и це», «в котором находится»). Это не просто визуальное сокращение таблицы результатов: фактически возвращаемые значения имеют длину 50 символов. Причина ограничения пока не установлена. Для кодов 1 и 2 длина составляет соответственно 30 и 42 символа.

Проверка метаданных столбца через `[medialog].[sys].[columns]` показала: `NAME` имеет тип `varchar`, `max_length = 100` байт, допускает `NULL`, collation `SQL_Latin1_General_CP1251_CI_AS`. Следовательно, ограничение столбца на уровне схемы не объясняет длину 50 символов у трёх значений: поле допускает до 100 байт. В текущих данных эти значения фактически хранятся длиной 50 символов; почему они были сохранены в таком виде, пока неизвестно.

**Подтверждённые наблюдения:**

1. Справочник содержит 5 строк с кодами `CENTERSTID` от 0 до 4.
2. `FIAC_CENTERST_ID` является внутренним ключом Medialog, а `CENTERSTID` — кодом признака центра.
3. По видимым наименованиям коды описывают отсутствие признака центра, центр района, центр региона, совмещение двух видов центра и центральный район региона.
4. Прямое соответствие `CENTERSTID` какому-либо полю или набору полей XML ГАР не установлено. Нельзя назначать этому полю значения на основании похожего названия без проверки семантики источника.
5. KRN-поля являются служебными метаданными Medialog и не должны заполняться данными ГАР.

**Вывод:** `FIAC_CENTERST` — небольшой справочник признаков административного центра. До установления источника и семантики соответствующего признака в ГАР перенос `CENTERSTID` в импортируемые данные не обоснован.


Проверка системного каталога `[medialog].[sys].[foreign_key_columns]` на внешние ключи из `[medialog].[dbo].[FIAC_ADDROBJ]` в `[medialog].[dbo].[FIAC_CENTERST]` вернула пустой результат.

Это означает, что формальная связь FOREIGN KEY между таблицами не объявлена. Ранее установленное распределение `FIAC_ADDROBJ.CENTSTATUS` также показало, что во всех 1 643 611 строках поле равно `NULL`. Поэтому фактическое использование `CENTSTATUS` для ссылки на `CENTERSTID` текущим снимком базы не подтверждается. Возможное логическое соответствие по назначению названий остаётся гипотезой и требует отдельного подтверждения по исходной модели ФИАС/ГАР.


Дополнительная проверка метаданных столбца `[medialog].[dbo].[FIAC_ADDROBJ].CENTSTATUS` не обнаружила DEFAULT-ограничения и CHECK-ограничения, относящихся к этому столбцу. В результате все четыре поля запроса (имя и определение DEFAULT, имя и определение CHECK) имеют значение `NULL`.

В совокупности текущие проверки не выявили формального FK, DEFAULT или CHECK для `CENTSTATUS`; кроме того, все значения этого столбца в текущем снимке равны `NULL`. Его предполагаемое назначение как ссылки на `FIAC_CENTERST` остаётся неподтверждённым.


Проверка определений триггеров таблицы `[medialog].[dbo].[FIAC_ADDROBJ]` поиском по тексту `CENTSTATUS` вернула пустой результат. Среди доступных определений триггеров этой таблицы упоминание столбца не обнаружено. Это не исключает обращений к нему из процедур, функций, представлений, динамического SQL или внешнего приложения.


Поиск по определениям SQL-модулей схемы `dbo` в `[medialog].[sys].[sql_modules]` с условием `definition LIKE '%CENTSTATUS%'` также вернул пустой результат. В доступных определениях процедур, функций и представлений схемы `dbo` упоминание `CENTSTATUS` не найдено. Это не исключает использование столбца в приложении, динамическом SQL, зашифрованных или недоступных модулях, а также в объектах других схем.


Поиск по именам столбцов всех таблиц схемы `dbo` по шаблонам `%CENTERST%` и `%CENTSTATUS%` обнаружил только три столбца: `FIAC_ADDROBJ.CENTSTATUS`, `FIAC_CENTERST.FIAC_CENTERST_ID` и `FIAC_CENTERST.CENTERSTID`. Других столбцов с такими фрагментами имён в таблицах схемы `dbo` не найдено. Это подтверждает отсутствие очевидной альтернативной табличной ссылки по сходному имени, но не исключает связь через столбцы с другими названиями или через код приложения.


Проверка `[medialog].[sys].[sql_expression_dependencies]` по `referenced_entity_name = 'FIAC_CENTERST'` вернула одну зависимость с типом `SQL_TRIGGER`. Поля схемы и имени ссылающегося объекта в результате оказались `NULL`, поэтому конкретный триггер и его таблица-владелец пока не определены. Это уточняет предыдущие результаты: текстовый поиск `CENTSTATUS` в триггерах не обнаружил совпадений, но зависимость SQL Server от `FIAC_CENTERST` всё же зарегистрирована. Требуется отдельно идентифицировать триггер и изучить его определение.


Проверка метаданных найденной зависимости выявила триггер с именем `tU_FIAC_CENTERST` и ID `919582960`. В результате запроса к `[medialog].[sys].[triggers]` его `IS_DISABLED = 0`, то есть триггер не отключён. При этом `PARENT_CLASS = OBJECT_OR_COLUMN`, но сведения о родительской схеме и таблице вернулись как `NULL`; `OBJECT_DEFINITION` также вернул `NULL`. Поэтому владелец триггера и его логика пока не установлены. Нельзя считать, что триггер не содержит кода: отсутствие определения в этом результате само по себе не объясняет причину недоступности текста. Следующий шаг — проверить согласованность `parent_id` с каталогами объектов/таблиц и метаданные самого триггера, не изменяя базу.


Уточняющий запрос по `object_id = 919582960` разрешил неопределённость с владельцем триггера. `tU_FIAC_CENTERST` действительно является DML-триггером таблицы `[medialog].[dbo].[FIAC_CENTERST]`: `parent_id = 814534581`, родительский объект найден в `sys.tables` как `FIAC_CENTERST` схемы `dbo`, тип объекта — `USER_TABLE`. Триггер включён (`is_disabled = 0)); дата создания — 2018-02-02, дата изменения — 2024-03-11. В отличие от прежнего результата `OBJECT_DEFINITION`, проверка наличия текста в `sys.sql_modules` показала `DEFINITION_IS_NULL = 0`. Следовательно, определение доступно через `sys.sql_modules.definition`, и его следует прочитать напрямую. Причина прежнего `NULL` от `OBJECT_DEFINITION` по имеющимся данным не установлена.


Прочитано определение триггера `tU_FIAC_CENTERST`. Это триггер `FOR UPDATE` таблицы `[medialog].[dbo].[FIAC_CENTERST]`. Он сразу завершает работу, если обновление не затронуло строки, глобально отключены триггеры через `dbo.TriggersEnabled()` либо уровень вложенности этого триггера больше 1. При обычном выполнении он получает пользовательский идентификатор из `dbo.get_session_param('MEDECINS_ID')`, локальный идентификатор базы из `RM_DATABASES` (`IS_LOCAL = 1`) и серверное время с обнулением миллисекунд. Затем для обновлённых строк по `FIAC_CENTERST_ID` восстанавливает/сохраняет поля создания через `COALESCE(deleted, inserted)` (`KRN_CREATE_DATE`, `KRN_CREATE_USER_ID`, `KRN_CREATE_DATABASE_ID`, `KRN_GUID`) и записывает поля последнего изменения (`KRN_MODIFY_DATE`, `KRN_MODIFY_USER_ID`, `KRN_MODIFY_DATABASE_ID`). В тексте триггера нет обращений к `CENTSTATUS`, `FIAC_ADDROBJ` или логики сопоставления кодов центра с адресными объектами. Таким образом, обнаруженная зависимость от `FIAC_CENTERST` объясняется служебным UPDATE-триггером аудита KRN-полей, а не механизмом заполнения `FIAC_ADDROBJ.CENTSTATUS`. Это согласуется с тем, что `CENTSTATUS` во всех строках `FIAC_ADDROBJ` равен NULL; способ его исторического или внешнего заполнения не установлен.


Структура `[medialog].[dbo].[FIAC_CURENTST]` по результату запроса к системному каталогу содержит 10 столбцов: `FIAC_CURENTST_ID int NOT NULL`, `CURENTSTID int NOT NULL`, `NAME varchar(100) NULL` и семь служебных KRN-полей (`KRN_CREATE_DATE`, `KRN_CREATE_USER_ID`, `KRN_MODIFY_DATE`, `KRN_MODIFY_USER_ID`, `KRN_CREATE_DATABASE_ID`, `KRN_MODIFY_DATABASE_ID`, `KRN_GUID`), все nullable. По уточнению пользователя, KRN-поля заполняются автоматически триггерами; при загрузке классификатора их нельзя трактовать как поля данных ГАР или заполнять значениями из исходного пакета. `FIAC_CURENTST_ID` — внутренний идентификатор таблицы Medialog, `CURENTSTID` — отдельный код справочника; их взаимная семантика и соответствие справочникам ГАР пока не установлены.


Содержимое справочника `[medialog].[dbo].[FIAC_CURENTST]` (100 строк) показывает последовательность кодов `CURENTSTID` от 0 до 99. Для кода 0 указано «Актуальный», для кодов 1–50 и 52–98 — «Исторический», для кода 51 — «Переподчиненный», для кода 99 — «Несуществующий». Поле `FIAC_CURENTST_ID` в показанном наборе равно `CURENTSTID + 1`, но это наблюдение по текущему справочнику, а не доказательство универсального правила генерации ID. Названия позволяют предположить, что справочник описывает статус актуальности адресного объекта и может соответствовать `FIAC_ADDROBJ.CURRSTATUS`; прямое использование этой связи в коде пока не подтверждено. В текущем снимке `FIAC_ADDROBJ.CURRSTATUS` ранее был обнаружен равным 0 во всех 1 643 611 строках, поэтому исторические статусы в этой таблице не представлены. Следующий шаг — проверить, где в доступных SQL-модулях используется `CURENTSTID` или `FIAC_CURENTST`.


Поиск упоминаний `CURENTSTID` и `FIAC_CURENTST` в доступных определениях SQL-модулей схемы dbo вернул только три триггера самой таблицы справочника: `tD_FIAC_CURENTST` (DELETE), `tI_FIAC_CURENTST` (INSERT) и `tU_FIAC_CURENTST` (UPDATE). Ни процедур, функций, представлений или триггеров других таблиц, использующих этот справочник, запрос не обнаружил. Следовательно, найденные модули подтверждают наличие служебных триггеров на самом справочнике, но не подтверждают фактическую связь `FIAC_ADDROBJ.CURRSTATUS` с `FIAC_CURENTST.CURENTSTID`. Такая связь остаётся семантически вероятной по значениям кодов, но технически не доказанной.


Прочитано определение триггера `tI_FIAC_CURENTST`. Это триггер `FOR INSERT` таблицы `[medialog].[dbo].[FIAC_CURENTST]`. При включённых триггерах он проверяет для всех вставляемых строк значения `KRN_CREATE_DATABASE_ID` и `KRN_MODIFY_DATABASE_ID`: каждое значение может быть `NULL` либо должно существовать как `RM_DATABASES.RM_DATABASES_ID`. При нарушении проверка вызывает ошибку 51001 с указанием дочерней таблицы `FIAC_CURENTST` и родительской `RM_DATABASES`, после чего откатывает транзакцию. Триггер не генерирует `FIAC_CURENTST_ID`, не проверяет уникальность или допустимость `CURENTSTID`, не проверяет `NAME` и не устанавливает значения KRN-полей. Следовательно, он обеспечивает только ссылочную проверку двух KRN-полей на справочник баз данных; механизм получения внутреннего PK и правила кодов этим триггером не определяются.


Прочитано определение триггера `tU_FIAC_CURENTST`. Это триггер `FOR UPDATE` таблицы `[medialog].[dbo].[FIAC_CURENTST]`. При обычном выполнении он получает пользователя из `dbo.get_session_param('MEDECINS_ID')`, локальную базу из `RM_DATABASES` по `IS_LOCAL = 1` и серверное время с обнулением миллисекунд. Для изменённых строк, сопоставленных по `FIAC_CURENTST_ID`, он сохраняет первоначальные `KRN_CREATE_DATE`, `KRN_CREATE_USER_ID`, `KRN_CREATE_DATABASE_ID` и `KRN_GUID` через `COALESCE(deleted, inserted)`, а также обновляет `KRN_MODIFY_DATE`, `KRN_MODIFY_USER_ID` и `KRN_MODIFY_DATABASE_ID`. Триггер не изменяет `FIAC_CURENTST_ID`, `CURENTSTID` или `NAME`, не проверяет допустимость кодов и не создаёт PK. Он обеспечивает сохранение аудита создания и фиксацию последнего изменения, но не раскрывает механизм получения внутреннего идентификатора.


Прочитано определение триггера `tD_FIAC_CURENTST`. Это триггер `FOR DELETE` таблицы `[medialog].[dbo].[FIAC_CURENTST]`. Для каждой удалённой строки он добавляет запись в `KRN_SYS_DELETE_TRACE_REALTIME`: имя таблицы `FIAC_CURENTST`, внутренний ID удалённой записи (`FIAC_CURENTST_ID`), её `KRN_GUID`, внешний ID пользователя из `dbo.get_session_param('MEDECINS_ID')` и `KRN_CREATE_DATABASE_ID`. Триггер не запрещает удаление, не проверяет связи с другими таблицами и не выполняет преобразований кодов справочника; его видимая функция — журналирование удаления. Вместе с ранее изученными INSERT- и UPDATE-триггерами это завершает анализ трёх триггеров `FIAC_CURENTST`: они проверяют KRN-ссылки при вставке, поддерживают KRN-аудит при обновлении и журналируют удаление. Ни один из них не задаёт правила `CURENTSTID` и не генерирует `FIAC_CURENTST_ID`.


Структура `[medialog].[dbo].[FIAC_OPERSTAT]` по результату запроса к системному каталогу содержит 10 столбцов: `FIAC_OPERSTAT_ID int NOT NULL`, `OPERSTATID int NOT NULL`, `NAME varchar(100) NULL` и семь служебных KRN-полей (`KRN_CREATE_DATE`, `KRN_CREATE_USER_ID`, `KRN_MODIFY_DATE`, `KRN_MODIFY_USER_ID`, `KRN_CREATE_DATABASE_ID`, `KRN_MODIFY_DATABASE_ID`, `KRN_GUID`), все nullable. По общему правилу, подтверждённому пользователем для KRN-полей адресных справочников, эти поля обслуживаются триггерами Medialog и не должны заполняться данными ГАР. `FIAC_OPERSTAT_ID` является внутренним PK Medialog, а `OPERSTATID` — отдельным кодом справочника; назначение кодов и соответствие полям ГАР пока не установлены. Следующий шаг — получить все 27 строк справочника и исследовать значения `OPERSTATID` и `NAME`.


Содержимое `[medialog].[dbo].[FIAC_OPERSTAT]` (27 строк) показывает, что `OPERSTATID` кодирует тип операции/изменения адресного объекта, а не его текущее состояние. Значения: 0 «Не определено», 1 «Инициация», 10 «Добавление», 20 «Изменение», 21 «Групповое Изменение», 23 «Редактирование протяжённых объектов», 24 «Групповое редактирование объектов», 25 размещение сведений о почтовых индексах по информации АО «Почта России», 26 обновление ОКТМО, 27 обновление ОКАТО, 28 обновление СОУН, 29 нормализация адресных параметров, 30 «Удаление», 31 удаление вследствие удаления вышестоящего объекта, 32 размещение сведений о кадастровых номерах по информации Росреестра, 40 присоединение адресного объекта (слияние), 41 переподчинение вследствие слияния вышестоящего объекта, 42 прекращение существования вследствие присоединения, 43 создание нового адресного объекта в результате слияния, 50 «Переподчинение», 51 переподчинение вследствие переподчинения вышестоящего, 52 прекращение существования вследствие переподчинения, 53 переподчинение вследствие изменения состава родительских объектов, 60 прекращение существования вследствие дробления, 61 создание нового адресного объекта в результате дробления, 70 восстановление прекратившего существование объекта, 71 внесение признака корректности объекта. Коды разреженные, диапазон 0–71. `FIAC_OPERSTAT_ID` в текущем наборе не является непрерывным: например, после 15 следует 18, 19, 21–27; поэтому внутренний PK нельзя выводить из `OPERSTATID` или считать равным коду плюс единица. Названия показывают семантику операций, но прямое соответствие `FIAC_ADDROBJ.OPERSTATUS` полю или справочнику ГАР пока не подтверждено; совпадение фрагмента имени `OPERSTAT` недостаточно. Следующий шаг — проверить, где в доступных SQL-модулях используется `OPERSTATID`, `FIAC_OPERSTAT` или `OPERSTATUS`.


Проверка SQL-модулей по `OPERSTATID`, `FIAC_OPERSTAT` и `OPERSTATUS` вернула только триггеры самой таблицы `dbo.FIAC_OPERSTAT` (`tD_`, `tI_`, `tU_`). Других хранимых SQL-модулей с этими фрагментами не найдено. Это подтверждает отсутствие обнаруженной SQL-бизнес-логики, связывающей справочник `FIAC_OPERSTAT` с `FIAC_ADDROBJ.OPERSTATUS`, но не исключает обращение к таблицам из клиентского кода или динамического SQL.


Проверка внешних ключей между таблицами `ADR_*` и `FIAC_*` вернула пустой результат: в SQL Server не обнаружено объявленных FK-связей внутри этих двух групп. Это не исключает логических связей, реализованных в приложении, триггерах, процедурах или по совпадающим значениям.

Рабочая архитектурная гипотеза проекта: `FIAC_*` — внутренний/служебный слой классификатора Medialog, `ADR_*` — слой адресных данных, используемый стандартным интерфейсом Medialog. Для нового загрузчика и будущего собственного интерфейса рассматривается отдельная схема SQL Server, в которой будут размещены собственные таблицы приложения и SQL-связи-псевдонимы (synonyms) на необходимые таблицы `dbo.FIAC_*` и `dbo.ADR_*`. Это пока архитектурное предложение, а не подтверждённое назначение всех существующих объектов. Synonyms не создают копии данных и не добавляют внешних ключей или гарантий целостности; они предоставляют альтернативные имена объектов. Перед реализацией нужно определить минимальный набор таблиц, на которые действительно потребуется ссылаться, и проверить права доступа и поведение используемого SQL-драйвера.


Структура `[medialog].[dbo].[RM_TABLES]` (38 столбцов) подтверждена пользовательским запросом. Основные поля регистрации таблиц: `RM_TABLES_ID` (внутренний ID), `RM_SCHEMES_ID` (ссылка на схему Medialog), `TABLE_NAME`, `TITLE`, `KEY_FIELDS`; дополнительные поля `IN_TABLE_NAME`, `IN_TITLE`, `IN_KEY_FIELDS` описывают входную/связанную таблицу. Признаки `IS_MAIN`, `USE_LOGICAL_NAMES`, `IS_VIEW`, `IS_KEY_SYNCHRO` задают свойства регистрации. `FILTER`, `CHANGE_FILTER`, `AUTO_FILTER`, `PARENT_CHANGE_FILTER`, `SYSTEM_CHANGE_FILTER` и `LOCAL_*FLT` относятся к фильтрации/изменениям; `SQL_SCRIPT` и `SQL_SCRIPT_DELETE` хранят SQL-сценарии; `IN_ALLOW_ADD/MODIFY/DELETE` задают разрешения операций для IN-таблицы; `LOG_RECORDS` и `LOG_FIELDS` описывают параметры журналирования. KRN-поля служебные. Эта структура подтверждает, что `RM_TABLES` является метаданными регистрации таблиц, но сама по себе не раскрывает полный состав метаданных полей, типов и связей: для этого нужно исследовать связанные RM-таблицы. Следующий шаг — получить записи RM_TABLES для ADR_* и FIAC_* и сопоставить их с `RM_SCHEMES_ID`.


Выборка `[medialog].[dbo].[RM_TABLES]` по `ADR_*` вернула 8 регистраций: `ADR_GOROD`, `ADR_OBLAST`, `ADR_REGION`, `ADR_STREET` зарегистрированы дважды — в `RM_SCHEMES_ID=1` и `RM_SCHEMES_ID=2`. Для всех восьми записей `TABLE_NAME` совпадает с `IN_TABLE_NAME`, `KEY_FIELDS` совпадает с `IN_KEY_FIELDS` и указывает на соответствующий `*_ID`; `IS_MAIN=0`, `USE_LOGICAL_NAMES=0`, `IS_VIEW=0`, `IS_KEY_SYNCHRO=1`, `IN_ALLOW_ADD=1`, `IN_ALLOW_MODIFY=1`, `IN_ALLOW_DELETE=1`. `ADR_PLAN_ELEMENT` в результате отсутствует, поэтому его регистрация в `RM_TABLES` пока не подтверждена. Повторная регистрация одних физических таблиц в двух схемах Medialog означает, что `RM_SCHEMES_ID` является важным контекстом регистрации; нельзя создавать собственную регистрацию или менять существующие записи, пока не выясним назначение обеих схем и правила их использования. Следующий шаг — прочитать справочник `[medialog].[dbo].[RM_SCHEMES]` (если он существует) и установить значения ID 1 и 2.


Структура `[medialog].[dbo].[RM_SCHEMES]` подтверждена: 26 столбцов. Идентификатор `RM_SCHEMES_ID`, имя `SCHEME_NAME`, обязательный `OUT_DATABASE_ID`; параметры входящего/исходящего обмена и каталогов (`OUT_DIR`, `IN_DATABASE_ID`, `IN_DIR`, `IN_PROCESSED_DIR`, `OUT_ERROR_DIR`, `OUT_PROCESSED_DIR`, `IN_ERROR_DIR`); параметры репликации/зеркалирования (`RPL_IMPL_VERSION`, `BACK_SCHEME_NAME`, `RM_MIRROR_SCHEMES_ID`, `MIRROR_TRANSPORT`, `MIRROR_FOLDERS`); флаги `ENABLED`, `CHECK_DBVER`, `USE_BROADCAST_QUERY` и текст ошибки версии `WRONG_DBVER_MSG`; KRN-поля служебные. По одной структуре нельзя определить назначение конкретных схем с ID 1 и 2 или подтвердить, что они являются отдельными схемами SQL Server: это записи конфигурации обмена/репликации Medialog. Следующий шаг — прочитать записи `RM_SCHEMES_ID` 1 и 2.


Содержимое `[medialog].[dbo].[RM_SCHEMES]` для ID 1 и 2 подтверждает двунаправленную репликацию НСИ между `CENTER` и `LOCAL`: запись 1 `CENTER-LOCAL` отправляет из базы 2 в базу 1 и принимает из базы 1 в базу 2 через каталог `D:\\NET\\RM_PACKETS\\CENTER-GB5`; запись 2 `LOCAL-CENTER` отправляет из базы 1 в базу 2 через `D:\\NET\\RM_PACKETS\\GB5-CENTER` и принимает обратный поток. Обе схемы включены (`ENABLED=1`), `RPL_IMPL_VERSION=1`, `USE_BROADCAST_QUERY=1`. Пользователь подтвердил исторический контекст: при первоначальном внедрении НСИ загружали из локальной базы внедренцев в базу организации через файлы. Следовательно, две регистрации `ADR_*` в `RM_TABLES` соответствуют двум направлениям/контекстам репликации, а не двум физическим SQL-схемам. Это важное архитектурное ограничение: собственную схему приложения нельзя проектировать как ещё одну запись репликации без отдельного понимания механизма Medialog. Для нашего загрузчика ГАР следует отдельно рассматривать прямую работу с физическими таблицами и собственный слой метаданных, не вмешиваясь в `RM_SCHEMES` и файловую репликацию Medialog.


## Метаданные полей ADR_* в RM_FIELDS (результат запроса № 68)

Проверены записи `[medialog].[dbo].[RM_FIELDS]`, связанные с таблицами `ADR_GOROD`, `ADR_OBLAST`, `ADR_REGION` и `ADR_STREET` в двух направлениях репликации: `RM_SCHEMES_ID=1` и `RM_SCHEMES_ID=2`.

В обоих направлениях зарегистрированы одни и те же четыре таблицы. Для каждой таблицы набор полей, их порядок (`ORD`), логические имена (`NAME`, `IN_NAME`), заголовки и параметры использования совпадают. Идентификаторы строк `RM_FIELDS_ID` различаются между направлениями.

Набор полей по таблицам:

- `ADR_OBLAST`: ключ `ADR_OBLAST_ID`, затем `NAME`, `SOCR`, `CODE`, `INDEKS` и служебные поля KRN.
- `ADR_REGION`: ключ `ADR_REGION_ID`, `NAME`, `SOCR`, `CODE`, `INDEKS`, ссылка `ADR_OBLAST_ID` и служебные поля KRN.
- `ADR_GOROD`: ключ `ADR_GOROD_ID`, `NAME`, `CODE`, `SOCR`, `INDEKS`, `NO_STREET`, ссылки `ADR_OBLAST_ID` и `ADR_REGION_ID`, служебные поля KRN.
- `ADR_STREET`: ключ `ADR_STREET_ID`, `NAME`, `SOCR`, `CODE`, `INDEKS`, ссылка `ADR_GOROD_ID` и служебные поля KRN.

Во всех четырёх таблицах только поле первичного ключа имеет `IS_REQUIRED=1`. Все остальные показанные поля имеют `IS_REQUIRED=0`, включая поля связей между уровнями адресного классификатора. Это характеристика метаданных репликации Medialog; она сама по себе не доказывает, что в физической таблице нет ограничений NOT NULL или что такие связи можно безопасно оставлять пустыми при загрузке.

Во всех строках `NAME` совпадает с `IN_NAME`. Параметры `USE_CONST_ADD`, `USE_CONST_UPDATE`, `USE_CONST_SEARCH` и `USE_FIELD` равны нулю. Значения `CONST_VALUE` пусты. Следовательно, в этих записях метаданных не задано использование констант или подстановки другого поля для добавления, обновления и поиска.

В `DATATYPE` встречаются коды 1, 3, 4 и 11. Их соответствие типам данных Medialog по этому запросу не установлено. Не интерпретировать эти коды как SQL-типы до обнаружения справочника/описания кодов.

В выборке нет регистрации `ADR_PLAN_ELEMENT` ни для схемы 1, ни для схемы 2. При этом физическое наличие этой таблицы подтверждено ранее. Поэтому нельзя считать, что все физические адресные таблицы участвуют в стандартной файловой репликации Medialog.

### Выводы для проектирования загрузчика ГАР

1. Четыре таблицы `ADR_OBLAST`, `ADR_REGION`, `ADR_GOROD`, `ADR_STREET` входят в метаданные двух направлений репликации Medialog; состав их полей одинаков.
2. `ADR_PLAN_ELEMENT` не входит в полученную конфигурацию репликации. Причина отсутствия пока неизвестна.
3. Метаданные `RM_FIELDS` описывают конфигурацию Medialog, но не заменяют анализ физических типов, ограничений, триггеров и правил формирования ключей.
4. До реализации записи ГАР необходимо отдельно определить назначение кодов `DATATYPE`, правила заполнения KRN-полей и PK, а также модель размещения адресных объектов ГАР по таблицам Medialog.


## Проверка ADR_STREET.OBJECTID по AOGUID (запросы № 86–90)

### Сопоставление улиц с FIAC_ADDROBJ (запрос № 86)

Фактические результаты пользователя:

| Показатель | Значение |
|---|---:|
| Всего строк ADR_STREET | 1 586 063 |
| ADR_STREET без AOGUID | 259 064 |
| Строк с заполненным AOGUID, найденных в FIAC_ADDROBJ | 1 326 999 |
| Строк с заполненным AOGUID, не найденных в FIAC_ADDROBJ | 0 |
| Совпадающий OBJECTID среди сопоставленных строк | 1 284 789 |
| Различающийся OBJECTID среди сопоставленных строк | 0 |

Первоначальный подсчёт совпадающих OBJECTID не включал строки, в которых OBJECTID с одной из сторон равен NULL: сравнение SQL с NULL не возвращает TRUE.

### Проверка NULL OBJECTID (запрос № 87)

Соединение ADR_STREET и FIAC_ADDROBJ по AOGUID дало:

| Показатель | Значение |
|---|---:|
| Сопоставлено по AOGUID | 1 326 999 |
| ADR_STREET.OBJECTID IS NULL | 42 210 |
| FIAC_ADDROBJ.OBJECTID IS NULL | 0 |
| OBJECTID совпадает | 1 284 789 |

Таким образом, все 42 210 строк, не попавших в подсчёт равенства OBJECTID, имеют NULL именно в ADR_STREET.OBJECTID. У соответствующих строк FIAC_ADDROBJ числовой OBJECTID заполнен. Несовпадений двух непустых OBJECTID в этой выборке не обнаружено.

### Распределение по населенным пунктам (запрос № 88)

Для 42 210 строк с NULL в ADR_STREET.OBJECTID были получены TOP 100 групп по ADR_GOROD_ID и названию ADR_GOROD, отсортированных по числу улиц по убыванию. В верхней части результата:
- Лесной — 729;
- Екатеринбург — 410;
- Краснотурьинск — 229;
- Новоалександровка — 220;
- Улан-Удэ — 220;
- Саратов — 197;
- Верещагино — 187;
- Санкт-Петербург — 187;
- Челябинск — 165;
- Климовск — 150.

В выборке присутствуют как крупные города, так и небольшие населённые пункты, СНТ и ГСК. Это распределение не указывает на проблему, ограниченную одним городом или регионом. Результат TOP 100 не является полной географической статистикой по всем группам.

### Проверка атрибутов примеров (запрос № 89)

Пользователь получил до 100 примеров строк ADR_STREET с NULL OBJECTID и соответствующих строк FIAC_ADDROBJ, соединённых по AOGUID. В представленных примерах:
- ADR_STREET.NAME и FIAC_ADDROBJ.FORMALNAME совпадают;
- ADR_STREET.SOCR и FIAC_ADDROBJ.SHORTNAME совпадают по смыслу, иногда различается формат пробелов;
- в большинстве показанных примеров ADR_STREET.CODE совпадает с FIAC_ADDROBJ.PLAINCODE;
- FIAC_ADDROBJ.POSTALCODE в примерах NULL, поэтому он не подходит как универсальный критерий проверки;
- встречаются содержательные различия в наименованиях территорий садоводческих объединений, например «с/т Мечта» и «СТСН "Мечта"»;
- у отдельных объектов FIAC_ADDROBJ.PLAINCODE также NULL при заполненном ADR_STREET.CODE.

Эти примеры поддерживают сопоставление по AOGUID, но показывают, что текстовые атрибуты не следует требовать как абсолютно идентичные во всех случаях. Почтовый индекс нельзя считать обязательным подтверждающим полем для этого набора.

### Уникальность соответствий (запрос № 90)

Для строк ADR_STREET с NULL OBJECTID, соединённых с FIAC_ADDROBJ по AOGUID, получено:

| Показатель | Значение |
|---|---:|
| MATCHED_STREETS | 42 210 |
| DISTINCT_STREET_AOGUID | 42 210 |
| DISTINCT_FIAC_OBJECTID | 42 210 |
| NULL_FIAC_OBJECTID | 0 |

В проверенной выборке число строк, уникальных AOGUID и уникальных OBJECTID совпадает. Это подтверждает взаимно-однозначное соответствие на данном срезе данных: каждая из 42 210 улиц имеет отдельный AOGUID и отдельный заполненный FIAC_ADDROBJ.OBJECTID.

### Вывод для проектирования загрузчика

1. Для существующих строк ADR_STREET с заполненным AOGUID, но NULL OBJECTID, текущая база содержит однозначный источник OBJECTID в FIAC_ADDROBJ по точному AOGUID.
2. Такие строки следует показывать в предварительной диагностике как кандидатов на дозаполнение OBJECTID, а не как отсутствующие связи или дубли.
3. Потенциальное правило восстановления: использовать OBJECTID только при единственном совпадении AOGUID в FIAC_ADDROBJ и непустом OBJECTID; отсутствие или неоднозначность совпадения должны переводить строку в диагностику, а не в автоматическое изменение.
4. Это правило пока является выводом аудита текущего снимка базы, а не разрешением выполнять UPDATE. До реализации записи нужно отдельно проверить поведение OBJECTID в новых полных и дельта-выпусках ГАР, ограничения/триггеры ADR_STREET и сценарий транзакционного применения.
5. Никакие данные рабочей базы этими запросами не изменялись. Все запросы № 86–90 были read-only.



### Проверка улиц без AOGUID (запрос № 91)

Пользователь выполнил read-only запрос по [medialog].[dbo].[ADR_STREET] с условием AOGUID IS NULL. Результат:

| Показатель | Значение |
|---|---:|
| TOTAL_STREETS | 259 064 |
| NULL_OBJECTID | 259 064 |
| FILLED_OBJECTID | 0 |
| ARCHIVED (ARCHIVE = 1) | 259 064 |
| NOT_ARCHIVED (ARCHIVE = 0) | 0 |
| NULL_ARCHIVE | 0 |

В текущем снимке все 259 064 улицы без AOGUID одновременно имеют NULL OBJECTID и ARCHIVE = 1. Следовательно, это отдельная группа архивных записей, а не действующие улицы с пропущенными идентификаторами.

Для диагностики и проектирования обновления следует разделять:
1. 42 210 неархивных/текущих по имеющимся данным строк с заполненным AOGUID и NULL OBJECTID, для которых найден однозначный кандидат OBJECTID в FIAC_ADDROBJ по AOGUID (см. запросы № 86–90).
2. 259 064 строк с AOGUID IS NULL, OBJECTID IS NULL и ARCHIVE = 1. Их нельзя автоматически сопоставить с ГАР по AOGUID; наличие иных идентификаторов или пригодных правил сопоставления пока не исследовано.

Сам по себе ARCHIVE = 1 в текущем снимке не доказывает, что записи можно удалять или игнорировать при обновлении. Никаких изменений данных не выполнялось.
