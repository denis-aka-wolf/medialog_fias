# Структура адресных таблиц и связи Medialog

> Материал выделен из исходного аудита ГАР и Medialog. Результаты SQL приведены как пользовательские read-only проверки фактической базы на момент аудита. Неподтверждённые положения прямо отмечены как гипотезы или открытые вопросы.

Содержит подтверждённую структуру пяти ADR-таблиц и семи FIAC-таблиц, сведения о PK, полях связей и базовой модели данных.

---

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