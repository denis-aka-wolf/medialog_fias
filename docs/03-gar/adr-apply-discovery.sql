/*
  Read-only discovery for a future GAR -> Medialog ADR importer.
  Run in the target Medialog database. This script performs SELECT only.
  Results are needed to confirm internal key allocation and dependency rules.
*/

SET NOCOUNT ON;

-- 1. ADR primary keys, identity properties, defaults and column contracts.
SELECT
    t.name AS table_name,
    c.column_id,
    c.name AS column_name,
    ty.name AS type_name,
    c.max_length,
    c.precision,
    c.scale,
    c.is_nullable,
    c.is_identity,
    ic.seed_value,
    ic.increment_value,
    dc.definition AS default_definition,
    CASE WHEN pk.column_id IS NULL THEN 0 ELSE 1 END AS is_primary_key
FROM sys.tables AS t
INNER JOIN sys.columns AS c ON c.object_id = t.object_id
INNER JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
LEFT JOIN sys.identity_columns AS ic
    ON ic.object_id = c.object_id AND ic.column_id = c.column_id
LEFT JOIN sys.default_constraints AS dc
    ON dc.parent_object_id = c.object_id
    AND dc.parent_column_id = c.column_id
LEFT JOIN (
    SELECT ic.object_id, ic.column_id
    FROM sys.indexes AS i
    INNER JOIN sys.index_columns AS ic
        ON ic.object_id = i.object_id AND ic.index_id = i.index_id
    WHERE i.is_primary_key = 1
) AS pk ON pk.object_id = c.object_id AND pk.column_id = c.column_id
WHERE t.schema_id = SCHEMA_ID('dbo')
  AND t.name IN (
      'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD',
      'ADR_PLAN_ELEMENT', 'ADR_STREET'
  )
ORDER BY t.name, c.column_id;

-- 2. Trigger status and source code for all ADR tables.
SELECT
    t.name AS table_name,
    tr.name AS trigger_name,
    tr.is_disabled,
    tr.is_instead_of_trigger,
    OBJECT_DEFINITION(tr.object_id) AS trigger_definition
FROM sys.triggers AS tr
INNER JOIN sys.tables AS t ON t.object_id = tr.parent_id
WHERE t.schema_id = SCHEMA_ID('dbo')
  AND t.name IN (
      'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD',
      'ADR_PLAN_ELEMENT', 'ADR_STREET'
  )
ORDER BY t.name, tr.name;

-- 3. Declared foreign keys into or out of ADR tables.
SELECT
    fk.name AS foreign_key_name,
    child_schema.name AS child_schema,
    child_table.name AS child_table,
    child_column.name AS child_column,
    parent_schema.name AS parent_schema,
    parent_table.name AS parent_table,
    parent_column.name AS parent_column,
    fk.is_disabled,
    fk.is_not_trusted
FROM sys.foreign_keys AS fk
INNER JOIN sys.foreign_key_columns AS fkc
    ON fkc.constraint_object_id = fk.object_id
INNER JOIN sys.tables AS child_table
    ON child_table.object_id = fkc.parent_object_id
INNER JOIN sys.schemas AS child_schema
    ON child_schema.schema_id = child_table.schema_id
INNER JOIN sys.columns AS child_column
    ON child_column.object_id = fkc.parent_object_id
    AND child_column.column_id = fkc.parent_column_id
INNER JOIN sys.tables AS parent_table
    ON parent_table.object_id = fkc.referenced_object_id
INNER JOIN sys.schemas AS parent_schema
    ON parent_schema.schema_id = parent_table.schema_id
INNER JOIN sys.columns AS parent_column
    ON parent_column.object_id = fkc.referenced_object_id
    AND parent_column.column_id = fkc.referenced_column_id
WHERE (
    child_table.name LIKE 'ADR[_]%'
    OR parent_table.name LIKE 'ADR[_]%'
)
ORDER BY parent_table.name, child_table.name, fk.name;

-- 4. SQL modules that mention ADR keys or table names.
-- This is a search aid, not proof that every returned module allocates IDs.
SELECT
    s.name AS schema_name,
    o.name AS object_name,
    o.type_desc,
    m.definition
FROM sys.sql_modules AS m
INNER JOIN sys.objects AS o ON o.object_id = m.object_id
INNER JOIN sys.schemas AS s ON s.schema_id = o.schema_id
WHERE
    m.definition LIKE '%ADR_OBLAST_ID%'
    OR m.definition LIKE '%ADR_REGION_ID%'
    OR m.definition LIKE '%ADR_GOROD_ID%'
    OR m.definition LIKE '%ADR_PLAN_ELEMENT_ID%'
    OR m.definition LIKE '%ADR_STREET_ID%'
ORDER BY s.name, o.name;

-- 5. SQL sequences that may participate in key allocation.
SELECT
    SCHEMA_NAME(schema_id) AS schema_name,
    name AS sequence_name,
    TYPE_NAME(user_type_id) AS type_name,
    start_value,
    increment,
    current_value
FROM sys.sequences
ORDER BY schema_name, sequence_name;

-- 6. Table row counts and key-column availability.
SELECT
    t.name AS table_name,
    SUM(p.rows) AS row_count,
    MAX(CASE WHEN c.name = 'AOGUID' THEN 1 ELSE 0 END) AS has_aoguid,
    MAX(CASE WHEN c.name = 'OBJECTID' THEN 1 ELSE 0 END) AS has_objectid,
    MAX(CASE WHEN c.name = 'ARCHIVE' THEN 1 ELSE 0 END) AS has_archive
FROM sys.tables AS t
INNER JOIN sys.partitions AS p
    ON p.object_id = t.object_id AND p.index_id IN (0, 1)
LEFT JOIN sys.columns AS c ON c.object_id = t.object_id
WHERE t.schema_id = SCHEMA_ID('dbo')
  AND t.name IN (
      'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD',
      'ADR_PLAN_ELEMENT', 'ADR_STREET'
  )
GROUP BY t.name
ORDER BY t.name;

-- 7. Existing Medialog type vocabulary. Compare these values with the GAR
-- AS_OBJECT_LEVELS and AS_ADDR_OBJ_TYPES dictionaries from the same release.
IF OBJECT_ID('dbo.FIAC_ADDROBJ', 'U') IS NOT NULL
   AND COL_LENGTH('dbo.FIAC_ADDROBJ', 'AOLEVEL') IS NOT NULL
   AND COL_LENGTH('dbo.FIAC_ADDROBJ', 'SHORTNAME') IS NOT NULL
BEGIN
    SELECT
        AOLEVEL,
        SHORTNAME,
        COUNT_BIG(*) AS row_count
    FROM dbo.FIAC_ADDROBJ
    GROUP BY AOLEVEL, SHORTNAME
    ORDER BY AOLEVEL, SHORTNAME;
END;

-- 8. Existing ADR vocabulary by application table.
-- These are observations only; equal abbreviations do not prove equal GAR levels.
IF OBJECT_ID('dbo.ADR_OBLAST', 'U') IS NOT NULL
BEGIN
    SELECT 'ADR_OBLAST' AS table_name, SOCR, ARCHIVE,
        COUNT_BIG(*) AS row_count,
        SUM(CASE WHEN AOGUID IS NULL THEN 1 ELSE 0 END) AS null_aoguid_rows
    FROM dbo.ADR_OBLAST
    GROUP BY SOCR, ARCHIVE
    ORDER BY SOCR, ARCHIVE;
END;

IF OBJECT_ID('dbo.ADR_REGION', 'U') IS NOT NULL
BEGIN
    SELECT 'ADR_REGION' AS table_name, SOCR, ARCHIVE,
        COUNT_BIG(*) AS row_count,
        SUM(CASE WHEN AOGUID IS NULL THEN 1 ELSE 0 END) AS null_aoguid_rows
    FROM dbo.ADR_REGION
    GROUP BY SOCR, ARCHIVE
    ORDER BY SOCR, ARCHIVE;
END;

IF OBJECT_ID('dbo.ADR_GOROD', 'U') IS NOT NULL
BEGIN
    SELECT 'ADR_GOROD' AS table_name, SOCR, ARCHIVE,
        COUNT_BIG(*) AS row_count,
        SUM(CASE WHEN AOGUID IS NULL THEN 1 ELSE 0 END) AS null_aoguid_rows
    FROM dbo.ADR_GOROD
    GROUP BY SOCR, ARCHIVE
    ORDER BY SOCR, ARCHIVE;
END;

IF OBJECT_ID('dbo.ADR_PLAN_ELEMENT', 'U') IS NOT NULL
BEGIN
    SELECT 'ADR_PLAN_ELEMENT' AS table_name, SOCR, ARCHIVE,
        COUNT_BIG(*) AS row_count,
        SUM(CASE WHEN AOGUID IS NULL THEN 1 ELSE 0 END) AS null_aoguid_rows
    FROM dbo.ADR_PLAN_ELEMENT
    GROUP BY SOCR, ARCHIVE
    ORDER BY SOCR, ARCHIVE;
END;

IF OBJECT_ID('dbo.ADR_STREET', 'U') IS NOT NULL
BEGIN
    SELECT 'ADR_STREET' AS table_name, SOCR, ARCHIVE,
        COUNT_BIG(*) AS row_count,
        SUM(CASE WHEN AOGUID IS NULL THEN 1 ELSE 0 END) AS null_aoguid_rows
    FROM dbo.ADR_STREET
    GROUP BY SOCR, ARCHIVE
    ORDER BY SOCR, ARCHIVE;
END;


-- 9. Native Medialog integer-key allocator. Read-only inspection only.
-- IMPORTANT: do not EXEC dbo.up_get_id here. It advances the allocator.
SELECT
    CASE WHEN OBJECT_ID('dbo.up_get_id', 'P') IS NULL THEN 0 ELSE 1 END
        AS has_up_get_id,
    CASE WHEN OBJECT_ID('dbo.ID_VALUES', 'U') IS NULL THEN 0 ELSE 1 END
        AS has_id_values,
    CASE WHEN OBJECT_ID('dbo.ids_get_method', 'FN') IS NULL THEN 0 ELSE 1 END
        AS has_ids_get_method,
    OBJECT_DEFINITION(OBJECT_ID('dbo.up_get_id', 'P'))
        AS up_get_id_definition;

IF OBJECT_ID('dbo.ids_get_method', 'FN') IS NOT NULL
    EXEC sys.sp_executesql N'SELECT dbo.ids_get_method() AS allocator_method';

-- The known ADR table names are queried as candidate KEY_NAME values only.
-- Presence is useful evidence, absence is not proof that another key name
-- cannot be used. Confirm the exact KEY_NAME in Medialog's own insert logic.
IF OBJECT_ID('dbo.ID_VALUES', 'U') IS NOT NULL
BEGIN
    SELECT KEY_NAME, LAST_VALUE
    FROM dbo.ID_VALUES
    WHERE KEY_NAME IN (
        'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD',
        'ADR_PLAN_ELEMENT', 'ADR_STREET',
        'ADR_OBLAST_ID', 'ADR_REGION_ID', 'ADR_GOROD_ID',
        'ADR_PLAN_ELEMENT_ID', 'ADR_STREET_ID'
    )
    ORDER BY KEY_NAME;
END;

-- Search stored SQL modules for allocator calls near ADR inserts. This is a
-- discovery aid; dynamic SQL and application-side inserts may not be visible.
SELECT
    s.name AS schema_name,
    o.name AS object_name,
    o.type_desc,
    m.definition
FROM sys.sql_modules AS m
INNER JOIN sys.objects AS o ON o.object_id = m.object_id
INNER JOIN sys.schemas AS s ON s.schema_id = o.schema_id
WHERE
    m.definition LIKE '%up_get_id%'
    AND (
        m.definition LIKE '%ADR_OBLAST%'
        OR m.definition LIKE '%ADR_REGION%'
        OR m.definition LIKE '%ADR_GOROD%'
        OR m.definition LIKE '%ADR_PLAN_ELEMENT%'
        OR m.definition LIKE '%ADR_STREET%'
    )
ORDER BY s.name, o.name;
