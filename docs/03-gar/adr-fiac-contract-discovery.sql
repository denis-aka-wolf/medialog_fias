/*
  Read-only discovery for the GAR -> ADR/FIAC import contract.
  Safe to run against a production database: SELECT statements only.
  No procedure calls, ID allocation, temp tables, DDL or DML.
*/
SET NOCOUNT ON;

SELECT
    DB_NAME() AS database_name,
    @@VERSION AS sql_server_version;

-- 1. Exact columns, types, nullability, identity/computed/default metadata.
SELECT
    s.name AS schema_name,
    t.name AS table_name,
    c.column_id,
    c.name AS column_name,
    ty.name AS type_name,
    c.max_length,
    c.precision,
    c.scale,
    c.is_nullable,
    c.is_identity,
    c.is_computed,
    dc.definition AS default_definition
FROM sys.tables AS t
JOIN sys.schemas AS s ON s.schema_id = t.schema_id
JOIN sys.columns AS c ON c.object_id = t.object_id
JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
LEFT JOIN sys.default_constraints AS dc
    ON dc.object_id = c.default_object_id
WHERE s.name = N'dbo'
  AND t.name IN (
      N'ADR_OBLAST', N'ADR_REGION', N'ADR_GOROD',
      N'ADR_PLAN_ELEMENT', N'ADR_STREET',
      N'FIAC_ADDROBJ', N'FIAC_DADDROBJ', N'FIAC_CENTERST',
      N'FIAC_CURENTST', N'FIAC_OPERSTAT', N'FIAC_PARAMTYPES',
      N'FIAC_SOCRBASE'
  )
ORDER BY t.name, c.column_id;

-- 2. Primary/unique indexes, including the AOID uniqueness contract.
SELECT
    t.name AS table_name,
    i.name AS index_name,
    i.is_primary_key,
    i.is_unique,
    i.is_unique_constraint,
    ic.key_ordinal,
    c.name AS column_name
FROM sys.tables AS t
JOIN sys.schemas AS s ON s.schema_id = t.schema_id
JOIN sys.indexes AS i ON i.object_id = t.object_id
JOIN sys.index_columns AS ic
    ON ic.object_id = i.object_id AND ic.index_id = i.index_id
JOIN sys.columns AS c
    ON c.object_id = ic.object_id AND c.column_id = ic.column_id
WHERE s.name = N'dbo'
  AND t.name IN (
      N'ADR_OBLAST', N'ADR_REGION', N'ADR_GOROD',
      N'ADR_PLAN_ELEMENT', N'ADR_STREET',
      N'FIAC_ADDROBJ', N'FIAC_DADDROBJ', N'FIAC_CENTERST',
      N'FIAC_CURENTST', N'FIAC_OPERSTAT', N'FIAC_PARAMTYPES',
      N'FIAC_SOCRBASE'
  )
  AND i.index_id > 0
ORDER BY t.name, i.name, ic.key_ordinal;

-- 3. Triggers and their current enabled state.
SELECT
    t.name AS table_name,
    tr.name AS trigger_name,
    tr.is_disabled,
    tr.is_instead_of_trigger,
    OBJECT_DEFINITION(tr.object_id) AS trigger_definition
FROM sys.triggers AS tr
JOIN sys.tables AS t ON t.object_id = tr.parent_id
JOIN sys.schemas AS s ON s.schema_id = t.schema_id
WHERE s.name = N'dbo'
  AND t.name IN (
      N'ADR_OBLAST', N'ADR_REGION', N'ADR_GOROD',
      N'ADR_PLAN_ELEMENT', N'ADR_STREET',
      N'FIAC_ADDROBJ', N'FIAC_DADDROBJ', N'FIAC_CENTERST',
      N'FIAC_CURENTST', N'FIAC_OPERSTAT', N'FIAC_PARAMTYPES',
      N'FIAC_SOCRBASE'
  )
ORDER BY t.name, tr.name;

-- 4. Declared foreign keys touching the target address tables.
SELECT
    fk.name AS foreign_key_name,
    OBJECT_SCHEMA_NAME(fk.parent_object_id) AS child_schema,
    OBJECT_NAME(fk.parent_object_id) AS child_table,
    pc.name AS child_column,
    OBJECT_SCHEMA_NAME(fk.referenced_object_id) AS parent_schema,
    OBJECT_NAME(fk.referenced_object_id) AS parent_table,
    rc.name AS parent_column,
    fk.is_disabled,
    fk.is_not_trusted
FROM sys.foreign_keys AS fk
JOIN sys.foreign_key_columns AS fkc
    ON fkc.constraint_object_id = fk.object_id
JOIN sys.columns AS pc
    ON pc.object_id = fkc.parent_object_id
   AND pc.column_id = fkc.parent_column_id
JOIN sys.columns AS rc
    ON rc.object_id = fkc.referenced_object_id
   AND rc.column_id = fkc.referenced_column_id
WHERE OBJECT_NAME(fk.parent_object_id) LIKE N'ADR[_]%'
   OR OBJECT_NAME(fk.referenced_object_id) LIKE N'ADR[_]%'
ORDER BY child_table, foreign_key_name;

-- 5. ID allocator configuration and candidate ADR/FIAC keys.
SELECT
    OBJECT_ID(N'dbo.up_get_id', N'P') AS up_get_id_object_id,
    OBJECT_ID(N'dbo.ID_VALUES', N'U') AS id_values_object_id,
    OBJECT_ID(N'dbo.ids_get_method', N'FN') AS ids_get_method_object_id;

IF OBJECT_ID(N'dbo.ids_get_method', N'FN') IS NOT NULL
    SELECT dbo.ids_get_method() AS active_id_method;

IF OBJECT_ID(N'dbo.ID_VALUES', N'U') IS NOT NULL
    SELECT KEY_NAME, LAST_VALUE
    FROM dbo.ID_VALUES
    ORDER BY KEY_NAME;

IF OBJECT_ID(N'dbo.up_get_id', N'P') IS NOT NULL
    SELECT OBJECT_DEFINITION(OBJECT_ID(N'dbo.up_get_id')) AS up_get_id_definition;

-- 6. Read-only AOID / identity quality indicators.
IF OBJECT_ID(N'dbo.FIAC_ADDROBJ', N'U') IS NOT NULL
BEGIN
    SELECT
        COUNT_BIG(*) AS total_rows,
        SUM(CASE WHEN AOID IS NULL THEN 1 ELSE 0 END) AS null_aoid_rows,
        COUNT_BIG(DISTINCT AOID) AS distinct_aoid_values,
        SUM(CASE WHEN AOGUID IS NULL THEN 1 ELSE 0 END) AS null_aoguid_rows,
        SUM(CASE WHEN OBJECTID IS NULL THEN 1 ELSE 0 END) AS null_objectid_rows
    FROM dbo.FIAC_ADDROBJ;

    SELECT TOP (100)
        AOID, COUNT_BIG(*) AS row_count
    FROM dbo.FIAC_ADDROBJ
    GROUP BY AOID
    HAVING COUNT_BIG(*) > 1
    ORDER BY COUNT_BIG(*) DESC, AOID;
END;

-- 7. Search stored SQL modules for the real ADR key-allocation and write path.
-- This does not execute modules. Dynamic SQL and application-side code may
-- not be visible here, so an empty result is not proof that no such path exists.
SELECT
    s.name AS schema_name,
    o.name AS object_name,
    o.type_desc,
    m.definition
FROM sys.sql_modules AS m
JOIN sys.objects AS o ON o.object_id = m.object_id
JOIN sys.schemas AS s ON s.schema_id = o.schema_id
WHERE
    (
        m.definition LIKE N'%up_get_id%'
        OR m.definition LIKE N'%ID_VALUES%'
    )
    AND
    (
        m.definition LIKE N'%ADR_OBLAST%'
        OR m.definition LIKE N'%ADR_REGION%'
        OR m.definition LIKE N'%ADR_GOROD%'
        OR m.definition LIKE N'%ADR_PLAN_ELEMENT%'
        OR m.definition LIKE N'%ADR_STREET%'
        OR m.definition LIKE N'%FIAC_ADDROBJ%'
    )
ORDER BY s.name, o.name;
