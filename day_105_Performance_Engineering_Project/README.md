# Performance Engineering Project
## Tune a Deliberately Slow Database Workload

### 1. Project Overview

This project demonstrates practical database performance engineering by identifying and optimizing an intentionally inefficient database workload.

The application manages customers and their orders. It calculates the number and total value of completed orders for every customer.

The initial implementation uses an N+1 query pattern. The optimized implementation replaces repeated database queries with a single JOIN and aggregation operation.

The project compares execution times, verifies result consistency, and examines PostgreSQL execution plans.

### 2. Problem Statement

Consider a database containing:

- 2,000 customers.
- 10 orders per customer.
- 20,000 total orders.
- Multiple order statuses: completed, pending, and cancelled.

The requirement is to calculate:

1. Customer ID.
2. Customer name.
3. Number of completed orders.
4. Total value of completed orders.

#### Inefficient implementation

The baseline implementation:

1. Retrieves all customers.
2. Executes a separate order query for every customer.
3. Calculates order counts and amounts.
4. Returns the aggregated results.

For 2,000 customers, this produces 2,001 database queries.

This creates unnecessary network communication, query execution overhead, and repeated database operations.

#### Optimized implementation

The optimized implementation:

1. Uses a single SQL JOIN.
2. Applies conditional aggregation.
3. Groups records by customer.
4. Uses appropriate indexes.
5. Returns all customer summaries in one query.

### 3. Project Structure

    performance-engineering/
    |
    |-- performance_engineering.py
    |-- performance_engineering.js
    |-- performance_engineering.cpp
    |-- PerformanceEngineering.java
    |-- performance_engineering.sql
    |
    |-- README.md

Each implementation is independent.

Python, JavaScript, and PostgreSQL connect to an actual PostgreSQL database.

C++17 and Java 17 provide standalone workload simulations that compare inefficient repeated scans with optimized single-pass aggregation.

The C++ and Java implementations do not connect to PostgreSQL.

### 4. Technology Stack

| Component | Technology |
|---|---|
| Database | PostgreSQL 15+ |
| Python | Python 3.10+ |
| JavaScript | Node.js 20+ |
| C++ | C++17 |
| Java | Java 17 |
| SQL | PostgreSQL SQL |
| Benchmarking | High-resolution timers |
| Query analysis | EXPLAIN ANALYZE |
| Optimization | Composite indexes, JOIN, GROUP BY |

### 5. Database Schema

#### Customers

| Column | Type | Description |
|---|---|---|
| id | BIGINT | Primary key |
| name | VARCHAR(100) | Customer name |
| email | VARCHAR(255) | Unique email |
| created_at | TIMESTAMPTZ | Creation timestamp |

#### Orders

| Column | Type | Description |
|---|---|---|
| id | BIGINT | Primary key |
| customer_id | BIGINT | Customer foreign key |
| amount | NUMERIC(12,2) | Order value |
| status | VARCHAR(20) | Order status |
| created_at | TIMESTAMPTZ | Order timestamp |

Constraints enforce:

- Unique customer email addresses.
- Valid customer references.
- Non-negative order amounts.
- Supported order statuses.
- Non-null mandatory fields.

### 6. Performance Engineering Techniques

#### 6.1 Identify N+1 Queries

The baseline implementation executes:

    SELECT id, name FROM customers;

It then executes:

    SELECT COUNT(*), SUM(amount)
    FROM orders
    WHERE customer_id = ?
      AND status = 'completed';

The second query runs separately for every customer.

Total query count:

    1 + N

For 2,000 customers:

    1 + 2,000 = 2,001 queries

#### 6.2 Replace Repeated Queries with JOIN

The optimized query uses:

    SELECT
        c.id,
        c.name,
        COUNT(o.id) FILTER (
            WHERE o.status = 'completed'
        ) AS total_orders,
        COALESCE(
            SUM(o.amount) FILTER (
                WHERE o.status = 'completed'
            ),
            0
        ) AS total_amount
    FROM customers c
    LEFT JOIN orders o
        ON o.customer_id = c.id
    GROUP BY c.id, c.name
    ORDER BY c.id;

Advantages:

- One database round trip.
- Database-side aggregation.
- Reduced application overhead.
- Efficient handling of customers without orders.
- Consistent output structure.

#### 6.3 Create Composite Indexes

The main optimization index is:

    CREATE INDEX idx_orders_customer_status
    ON orders (customer_id, status);

This supports queries filtering on both customer ID and order status.

A secondary index supports time-based reporting:

    CREATE INDEX idx_orders_created_at
    ON orders (created_at);

Indexes are not automatically beneficial for every workload. Their usefulness depends on selectivity, table size, query patterns, write frequency, and PostgreSQL's query planner.

#### 6.4 Update Database Statistics

Execute:

    ANALYZE customers;
    ANALYZE orders;

PostgreSQL uses table statistics to estimate query costs and select execution strategies.

### 7. Execution Instructions

#### 7.1 Create PostgreSQL Database

Open PowerShell:

    psql -U postgres

Execute:

    CREATE DATABASE performance_lab;

Connect:

    \c performance_lab

#### 7.2 Python

Install the dependency:

    py -m pip install "psycopg[binary]"

Set the database connection:

    $env:DATABASE_URL="postgresql://postgres:postgres@localhost:5432/performance_lab"

Run:

    py performance_engineering.py

#### 7.3 JavaScript

Install the dependency:

    npm install pg

Set the connection:

    $env:DATABASE_URL="postgresql://postgres:postgres@localhost:5432/performance_lab"

Run:

    node performance_engineering.js

#### 7.4 C++17

Compile using GCC:

    g++ -std=c++17 -O2 -Wall -Wextra -pedantic performance_engineering.cpp -o performance_engineering.exe

Run:

    .\performance_engineering.exe

#### 7.5 Java 17

Compile:

    javac PerformanceEngineering.java

Run:

    java PerformanceEngineering

#### 7.6 PostgreSQL SQL

Execute:

    psql -U postgres -d performance_lab -f performance_engineering.sql

Important: The Python, JavaScript, and SQL implementations recreate their benchmark tables. Run them independently because they share database table names.

### 8. Benchmarking Methodology

Each workload executes five times.

The benchmark captures:

- Average execution time.
- Median execution time.
- Minimum execution time.
- Maximum execution time.

The comparison uses:

    Speedup =
        Baseline Average Time / Optimized Average Time

Execution-time reduction:

    Reduction (%) =
        (1 - Optimized Time / Baseline Time) * 100

A higher speedup indicates better performance.

A positive execution-time reduction indicates that the optimized workload is faster.

Results are machine-dependent. No fixed speedup is guaranteed.

For reliable measurements:

- Use the same machine.
- Use the same PostgreSQL configuration.
- Keep dataset sizes constant.
- Avoid unrelated database activity.
- Run multiple benchmark iterations.
- Distinguish warm-cache and cold-cache results.
- Consider network latency separately.
- Use median values alongside averages.

### 9. Query Plan Analysis

PostgreSQL supports:

    EXPLAIN ANALYZE

For more detailed diagnostics:

    EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
    SELECT ...;

Important execution-plan metrics:

| Metric | Meaning |
|---|---|
| Seq Scan | Sequential table scan |
| Index Scan | Index-based retrieval |
| Bitmap Heap Scan | Bitmap-assisted heap access |
| Nested Loop | Nested-loop join |
| Hash Join | Hash-based join |
| Merge Join | Sorted-input join |
| Actual Rows | Actual records processed |
| Execution Time | Total execution duration |
| Shared Hit Blocks | Blocks served from shared buffers |
| Shared Read Blocks | Blocks read into shared buffers |

An index scan is not automatically faster than a sequential scan. PostgreSQL may correctly choose a sequential scan when a substantial portion of the table must be read.

### 10. Complexity Analysis

Let:

- N = number of customers.
- M = number of orders.
- K = average number of orders per customer.

#### Baseline N+1 workload

Repeated order scanning:

    O(N × M)

Database round trips:

    O(N)

#### Optimized database workload

A JOIN with aggregation generally requires approximately:

    O(N + M)

The actual execution cost depends on the selected PostgreSQL execution plan, available indexes, memory, data distribution, and sorting or hashing operations.

#### C++ and Java implementations

Baseline:

    O(N × M)

Optimized single-pass aggregation:

    O(N + M)

Space complexity of the optimized in-memory implementation:

    O(N)

### 11. Validation and Error Handling

The implementations include:

- Database connection error handling.
- Parameterized SQL queries.
- Foreign-key constraints.
- Unique constraints.
- Numeric validation.
- Benchmark result validation.
- Output consistency checks.
- Invalid result-size detection.
- Execution-time measurements.
- Explicit database error reporting.

The optimized and baseline implementations must produce equivalent customer summaries.

The benchmark stops if the results differ.

### 12. Security Considerations

The project uses parameterized SQL in application-level database queries.

Recommended production practices:

1. Use a dedicated database account.
2. Avoid PostgreSQL superuser credentials in applications.
3. Store connection strings in environment variables.
4. Use TLS for remote database connections.
5. Restrict database network access.
6. Apply least-privilege database permissions.
7. Avoid exposing database credentials in logs.
8. Apply statement timeouts.
9. Monitor long-running transactions.
10. Never execute benchmark scripts against production databases.

The SQL implementation intentionally drops and recreates benchmark tables. Use a dedicated development database.

### 13. Important Technical Considerations

#### Index maintenance

Indexes increase storage requirements and can add overhead to INSERT, UPDATE, and DELETE operations.

Only retain indexes that support actual workload requirements.

#### Query caching

Repeated benchmark runs may benefit from PostgreSQL and operating-system caches.

This can affect measured execution times.

#### Connection pooling

Production applications should use connection pooling rather than opening a new database connection for every request.

#### Pagination

Large result sets should be retrieved using pagination or bounded queries when the application does not require every record at once.

#### Query monitoring

Useful PostgreSQL monitoring options include:

- pg_stat_statements
- pg_stat_activity
- pg_stat_user_indexes
- pg_stat_user_tables
- EXPLAIN ANALYZE

#### Production optimization

Additional optimization opportunities include:

- Partitioning large order tables.
- Materialized views for frequently requested summaries.
- Partial indexes for selective status values.
- Prepared statements.
- Appropriate connection-pool sizing.
- Query-level pagination.
- Read replicas for read-heavy workloads.
- Regular VACUUM and ANALYZE maintenance.

### 14. Expected Results

Successful execution should demonstrate:

1. Creation of 2,000 customers.
2. Creation of 20,000 orders.
3. Execution of the inefficient N+1 workload.
4. Execution of the optimized aggregation workload.
5. Successful creation of database indexes.
6. PostgreSQL execution-plan output.
7. Benchmark statistics.
8. Successful result consistency validation.

The optimized database query should reduce application-to-database round trips substantially.

The actual execution-time improvement must be measured rather than assumed.

### 15. Learning Outcomes

After completing this project, the developer should understand:

- Database performance engineering.
- N+1 query problems.
- SQL JOIN optimization.
- Conditional aggregation.
- Composite indexing.
- PostgreSQL execution plans.
- Query benchmarking.
- Database statistics.
- Query execution costs.
- Application/database communication overhead.
- Performance regression validation.
- Cross-language implementation strategies.

### 16. Project Completion Criteria

The project is considered successful when:

- All six implementations are complete.
- Python and JavaScript connect successfully to PostgreSQL.
- The PostgreSQL script executes successfully.
- C++17 compiles and runs.
- Java 17 compiles and runs.
- Baseline and optimized results match.
- Benchmark statistics are generated.
- PostgreSQL execution plans are inspected.
- Performance differences are documented.

**Final Objective:** Demonstrate how database workload analysis, query restructuring, indexing, and empirical benchmarking can improve application performance while preserving result correctness.
