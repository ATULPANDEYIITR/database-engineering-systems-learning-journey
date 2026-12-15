/*
============================================================
NOSQL FUNDAMENTALS
Why NoSQL Exists and Relational Database Limitations
============================================================

PostgreSQL implementation using JSONB.

Demonstrates:
1. Flexible document storage.
2. Different attributes for different products.
3. JSONB validation.
4. Category-based queries.
5. Attribute-based queries.
6. Indexing for query performance.
7. Duplicate prevention.
8. Document deletion.

PostgreSQL 14+
============================================================
*/

BEGIN;

-- ---------------------------------------------------------
-- 1. Create a document-oriented product table
-- ---------------------------------------------------------

CREATE TABLE IF NOT EXISTS nosql_products (
    document_id VARCHAR(100) PRIMARY KEY,
    product_name VARCHAR(200) NOT NULL,
    category VARCHAR(100) NOT NULL,
    price NUMERIC(14, 2) NOT NULL DEFAULT 0,
    attributes JSONB NOT NULL DEFAULT '{}'::JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT valid_document_id
        CHECK (length(trim(document_id)) > 0),

    CONSTRAINT valid_product_name
        CHECK (length(trim(product_name)) > 0),

    CONSTRAINT valid_category
        CHECK (length(trim(category)) > 0),

    CONSTRAINT valid_price
        CHECK (price >= 0),

    CONSTRAINT valid_attributes
        CHECK (jsonb_typeof(attributes) = 'object')
);

-- ---------------------------------------------------------
-- 2. Create indexes
-- ---------------------------------------------------------

CREATE INDEX IF NOT EXISTS idx_nosql_products_category
    ON nosql_products (category);

CREATE INDEX IF NOT EXISTS idx_nosql_products_attributes
    ON nosql_products USING GIN (attributes);

-- ---------------------------------------------------------
-- 3. Insert heterogeneous product documents
-- ---------------------------------------------------------

INSERT INTO nosql_products (
    document_id,
    product_name,
    category,
    price,
    attributes
)
VALUES
(
    'P001',
    'Laptop',
    'Electronics',
    75000,
    '{
        "processor": "Intel i7",
        "ram_gb": 16,
        "storage_gb": 512
    }'::JSONB
),
(
    'P002',
    'Smartphone',
    'Electronics',
    35000,
    '{
        "camera_mp": 50,
        "battery_mah": 5000,
        "screen_inches": 6.5
    }'::JSONB
),
(
    'P003',
    'Office Chair',
    'Furniture',
    8500,
    '{
        "material": "Mesh",
        "adjustable": true,
        "weight_capacity_kg": 120
    }'::JSONB
)
ON CONFLICT (document_id) DO NOTHING;

-- ---------------------------------------------------------
-- 4. Display all documents
-- ---------------------------------------------------------

SELECT
    document_id,
    product_name,
    category,
    price,
    attributes
FROM nosql_products
ORDER BY document_id;

-- ---------------------------------------------------------
-- 5. Search by category
-- ---------------------------------------------------------

SELECT
    document_id,
    product_name,
    category,
    attributes
FROM nosql_products
WHERE category = 'Electronics'
ORDER BY document_id;

-- ---------------------------------------------------------
-- 6. Search using a JSONB attribute
-- ---------------------------------------------------------

SELECT
    document_id,
    product_name,
    attributes
FROM nosql_products
WHERE attributes @> '{"ram_gb": 16}'::JSONB;

-- ---------------------------------------------------------
-- 7. Search using JSONB key existence
-- ---------------------------------------------------------

SELECT
    document_id,
    product_name,
    attributes
FROM nosql_products
WHERE attributes ? 'camera_mp';

-- ---------------------------------------------------------
-- 8. Extract an individual JSONB attribute
-- ---------------------------------------------------------

SELECT
    document_id,
    product_name,
    attributes ->> 'processor' AS processor,
    attributes ->> 'ram_gb' AS ram
FROM nosql_products
WHERE document_id = 'P001';

-- ---------------------------------------------------------
-- 9. Count documents by category
-- ---------------------------------------------------------

SELECT
    category,
    COUNT(*) AS product_count,
    AVG(price)::NUMERIC(14, 2) AS average_price
FROM nosql_products
GROUP BY category
ORDER BY category;

-- ---------------------------------------------------------
-- 10. Demonstrate document validation
-- ---------------------------------------------------------

DO $$
BEGIN
    BEGIN
        INSERT INTO nosql_products (
            document_id,
            product_name,
            category,
            price,
            attributes
        )
        VALUES (
            'P004',
            'Invalid Product',
            'Electronics',
            1000,
            '[]'::JSONB
        );

    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE
                'Invalid document rejected: attributes must be a JSON object.';
    END;

    BEGIN
        INSERT INTO nosql_products (
            document_id,
            product_name,
            category,
            price,
            attributes
        )
        VALUES (
            'P001',
            'Duplicate Laptop',
            'Electronics',
            1000,
            '{}'::JSONB
        );

    EXCEPTION
        WHEN unique_violation THEN
            RAISE NOTICE
                'Duplicate document ID rejected.';
    END;
END;
$$;

-- ---------------------------------------------------------
-- 11. Demonstrate deletion
-- ---------------------------------------------------------

DELETE FROM nosql_products
WHERE document_id = 'P003'
RETURNING document_id, product_name;

-- ---------------------------------------------------------
-- 12. Display remaining documents
-- ---------------------------------------------------------

SELECT
    document_id,
    product_name,
    category,
    price,
    attributes
FROM nosql_products
ORDER BY document_id;

COMMIT;

/*
============================================================
RELATIONAL VS NOSQL COMPARISON
============================================================

RELATIONAL DATABASES:
- Structured tables and predefined schemas.
- Strong relationships and foreign keys.
- Normalization reduces data duplication.
- SQL supports complex joins and transactions.
- Schema evolution may require migrations.

NOSQL DATABASES:
- Multiple data models: document, key-value,
  wide-column and graph.
- Flexible data structures.
- Document databases can store nested JSON-like data.
- Horizontal distribution is supported by many systems.
- Consistency and transaction guarantees depend
  on the specific database and configuration.

IMPORTANT:
PostgreSQL JSONB demonstrates flexible document storage
inside a relational database. It is not a separate NoSQL
database engine.
============================================================
*/
