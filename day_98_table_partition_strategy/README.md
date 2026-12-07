# Table Partition Strategy: Partition Pruning and Maintenance

## 1. Technical Scope

This project implements a time-based table partitioning system using monthly RANGE partitions.

The central objective is to organize large transactional datasets into smaller physical data segments while maintaining efficient query execution, controlled data retention, and predictable database maintenance.

The business scenario uses an event-processing platform that stores transactions associated with customers, categories, amounts, and event dates.

The five implementations demonstrate different engineering perspectives:

| Implementation | Main responsibility |
|---|---|
| Python | Partition simulation and operational analysis |
| JavaScript | Asynchronous ingestion and event-driven maintenance |
| C++17 | Partition routing and query optimization engine |
| Java 17 | Enterprise partition governance |
| PostgreSQL | Physical table partitioning and database operations |

## 2. Partitioning Concepts

### 2.1 Table partitioning

Table partitioning divides a logically unified table into multiple physical tables called partitions.

Applications continue interacting with the parent table while the database routes records to the appropriate partition.

For example:

    events
       |
       +-- events_2026_01
       +-- events_2026_02
       +-- events_2026_03
       +-- events_2026_04
       +-- events_2026_05
       +-- events_2026_06

Each child partition represents a defined range of event dates.

The logical table remains `events`, while individual partitions hold separate portions of its data.

### 2.2 Partition key

A partition key determines how records are distributed among partitions.

This project uses `event_date`.

The partition key should reflect common query predicates, data lifecycle requirements, and the distribution of incoming records.

A suitable partition key can reduce the number of physical partitions accessed during query execution.

### 2.3 RANGE partitioning

RANGE partitioning assigns records according to ordered, non-overlapping intervals.

Monthly boundaries follow a half-open interval convention.

| Partition | Lower boundary | Upper boundary |
|---|---|---|
| January | 2026-01-01 | 2026-02-01 |
| February | 2026-02-01 | 2026-03-01 |
| March | 2026-03-01 | 2026-04-01 |
| April | 2026-04-01 | 2026-05-01 |

The interval includes its lower boundary but excludes its upper boundary.

For February:

`[2026-02-01, 2026-03-01)`

An event dated February 28 belongs to February. An event dated March 1 belongs to March.

This arrangement prevents overlapping partition boundaries.

### 2.4 Other partitioning strategies

The following strategies have different distribution characteristics.

| Strategy | Distribution mechanism | Suitable workload |
|---|---|---|
| RANGE | Ordered value intervals | Dates, timestamps, numeric ranges |
| LIST | Explicit value groups | Regions, categories, business units |
| HASH | Hash-based distribution | Uniform distribution across partitions |
| Composite | Combination of strategies | Large multidimensional datasets |

RANGE partitioning is selected because the scenario involves time-oriented transactions and retention requirements.

LIST partitioning is useful when records belong to a limited set of business categories.

HASH partitioning can distribute records across partitions when there is no natural range-based access pattern.

Composite partitioning combines methods, such as monthly RANGE partitions with HASH subpartitions.

## 3. Partition Pruning

### 3.1 Definition

Partition pruning is the process of excluding partitions that cannot contain rows satisfying a query predicate.

The database evaluates the partition boundaries against the query conditions and avoids unnecessary partition scans.

Consider six monthly partitions:

- January
- February
- March
- April
- May
- June

A query requesting February and March does not need to scan the other four partitions.

The resulting access pattern is:

    Query: February through March

    January    -> Pruned
    February   -> Scanned
    March      -> Scanned
    April      -> Pruned
    May        -> Pruned
    June       -> Pruned

Four of six partitions are excluded.

The pruning ratio is:

\[
\text{Pruning Ratio}
=
\frac{\text{Partitions Pruned}}
{\text{Total Partitions}}
\times 100
\]

For this example:

\[
\frac{4}{6}\times100=66.67\%
\]

This is a partition-count metric, not a direct measurement of execution-time improvement.

### 3.2 Predicate selection

A query should express conditions directly against the partition key.

Preferred predicate:

`event_date >= DATE '2026-02-01' AND event_date < DATE '2026-04-01'`

This provides explicit lower and upper boundaries.

A function applied to the partition key can make pruning less effective when the database cannot transform the expression into partition bounds.

For example:

`DATE_TRUNC('month', event_date) = DATE '2026-02-01'`

The direct range predicate is generally preferable.

### 3.3 Static and runtime pruning

Static pruning occurs when the database can determine irrelevant partitions during query planning.

Runtime pruning occurs when partition eligibility depends on values available during execution.

Runtime pruning can be useful for parameterized queries, prepared statements, and certain join operations.

PostgreSQL supports execution-time partition pruning in addition to planning-time pruning.

### 3.4 Partition pruning versus indexes

Partition pruning and indexing solve different problems.

| Mechanism | Function |
|---|---|
| Partition pruning | Eliminates entire partitions |
| B-tree index | Locates matching rows within a relation |
| Composite index | Supports multiple related search conditions |
| BRIN index | Summarizes physically correlated ranges of values |

Pruning reduces the number of relations accessed.

Indexes reduce the amount of data examined within the relations that remain.

A partitioned table can benefit from both techniques.

An index does not automatically eliminate irrelevant partitions.

## 4. Partition Lifecycle

A partition requires a controlled lifecycle.

    Planning
       |
       v
    Creation
       |
       v
    Data Ingestion
       |
       v
    Query Processing
       |
       v
    Monitoring
       |
       v
    Analysis and Maintenance
       |
       v
    Retention Evaluation
       |
       v
    Detachment or Removal

### 4.1 Partition creation

Monthly partitions should be created before their data ingestion period begins.

This avoids insertion failures caused by missing partition boundaries.

The Python, JavaScript, C++, and Java implementations provide explicit partition creation operations.

The PostgreSQL implementation uses:

- `create_month_partition()`
- `create_partition_range()`

Partition creation is idempotent at the catalog level for partitions already registered by the maintenance function.

### 4.2 Data routing

The database routes an inserted row according to its partition key.

For example:

`event_date = DATE '2026-03-15'`

The row belongs to the March partition.

The application implementations simulate this routing through monthly partition lookup.

A missing partition is treated as an operational failure rather than silently assigning data to an incorrect location.

### 4.3 Partition maintenance

Partition maintenance includes:

- Creating upcoming partitions.
- Checking partition boundaries.
- Creating and validating indexes.
- Updating statistics.
- Monitoring storage usage.
- Removing expired partitions.
- Reviewing partition metadata.
- Recording maintenance operations.

Maintenance should be scheduled according to ingestion volume and workload requirements.

## 5. Partition Retention

Retention determines how long historical data remains available in the active partition structure.

For a four-month retention policy evaluated in July 2026:

| Partition | Retention action |
|---|---|
| January | Remove |
| February | Remove |
| March | Remove |
| April | Retain |
| May | Retain |
| June | Retain |

The cutoff is April 1, 2026.

A partition is eligible for removal when its upper boundary is less than or equal to the cutoff.

This boundary-based rule prevents partial deletion of a partition that still contains data within the retention period.

### 5.1 DROP versus DELETE

These operations have different effects.

| Operation | Behavior |
|---|---|
| DELETE | Removes selected rows |
| TRUNCATE | Removes all rows from a relation |
| DROP TABLE | Removes the relation |
| DETACH PARTITION | Separates a child from its parent |
| ATTACH PARTITION | Associates an existing table with a partitioned parent |

Dropping an expired partition can be substantially more efficient than deleting millions of individual rows.

Partition removal also changes the partition catalog and must be reflected in operational metadata.

### 5.2 Detachment and archival

Detachment is useful when historical data must be retained outside the active partition hierarchy.

An archival workflow can be:

    Active Partition
          |
          v
    Detach Partition
          |
          v
    Validate Archived Data
          |
          v
    Transfer to Archive Storage
          |
          v
    Retain or Remove Active Copy

Detachment alone does not provide a complete archival solution. Data validation, backup, access controls, and archival verification remain necessary.

## 6. Python Implementation

The Python program implements an in-memory partition management system.

### 6.1 Domain model

The main structures are:

- `Event`: transaction data.
- `Partition`: monthly data container.
- `PartitionManager`: partition catalog and management operations.
- `PartitionStatus`: partition lifecycle state.

The catalog uses a dictionary keyed by partition name.

This supports average constant-time partition lookup.

The event identifier registry uses a set to detect duplicate identifiers.

### 6.2 Partition creation

`create_partition()` calculates the beginning and end of a month.

`create_partitions()` generates all required monthly partitions within a supplied interval.

The implementation uses date arithmetic rather than fixed-length month calculations.

This handles months with different numbers of days and year transitions.

### 6.3 Batch validation

The batch insertion operation validates every event before inserting any event.

This prevents ordinary validation failures from causing partial batch insertion.

It also checks:

- Duplicate event identifiers.
- Invalid customer identifiers.
- Negative amounts.
- Empty categories.
- Missing partitions.

### 6.4 Query execution

The `prune()` method identifies overlapping partition intervals.

The `query()` method scans only selected partitions and applies additional filters.

The result contains:

- Selected partitions.
- Pruned partitions.
- Examined rows.
- Returned events.
- Pruning ratio.

The program uses an in-memory representation, so it demonstrates partition-selection logic rather than PostgreSQL execution behavior.

### 6.5 Retention

`maintain_retention()` removes expired partitions and their event identifiers.

The operation updates the partition catalog and maintenance history.

## 7. JavaScript Implementation

The JavaScript implementation focuses on asynchronous ingestion and event-driven operational behavior.

### 7.1 Event-driven architecture

`PartitionManager` extends Node.js `EventEmitter`.

It emits events for:

- Partition creation.
- Event insertion.
- Batch completion.
- Batch rollback.
- Index creation.
- Query completion.
- Maintenance completion.

This separates partition operations from monitoring and reporting responsibilities.

### 7.2 Asynchronous ingestion

The `insertBatch()` method uses asynchronous workers.

The concurrency limit controls the maximum number of active workers.

Input validation occurs before ingestion.

A snapshot of the existing event state supports rollback when an unexpected insertion failure occurs.

The implementation is a single-process simulation. It does not provide database-grade isolation or distributed transaction guarantees.

### 7.3 Query planning

`planQuery()` identifies partitions whose date intervals overlap the requested interval.

`query()` then examines the records in those partitions.

The method returns execution metrics and matching records.

### 7.4 Operational reporting

The implementation writes a JSON partition report using Node.js filesystem operations.

The report contains partition boundaries, row counts, indexes, and maintenance history.

## 8. C++17 Implementation

The C++ implementation focuses on efficient partition catalog management and explicit domain modeling.

### 8.1 Data structures

| Structure | Purpose |
|---|---|
| `Date` | Validated calendar representation |
| `Event` | Transaction record |
| `Partition` | Partition metadata and rows |
| `QueryPlan` | Selected and excluded partitions |
| `QueryResult` | Query output and scan metrics |
| `PartitionManager` | Partition operations |

A `std::map` stores partitions by their names.

A `std::set` stores global event identifiers.

The map maintains ordered partition metadata, making inventory reporting straightforward.

### 8.2 Query planning

The query planner compares the requested interval with each partition interval.

Two intervals overlap when:

\[
P_{start}<Q_{end}
\]

and

\[
Q_{start}<P_{end}
\]

This interval-overlap test correctly handles half-open date ranges.

### 8.3 Retention

The maintenance function removes partitions whose upper boundary has expired.

It also removes their event identifiers from the global registry.

### 8.4 Performance considerations

Partition lookup through the map has logarithmic lookup complexity.

Partition planning examines the catalog, giving:

\[
O(P)
\]

where \(P\) is the number of partitions.

Query scanning depends on the rows in the selected partitions rather than all rows in the dataset.

The implementation is an educational in-memory engine. It does not implement disk-based storage, a buffer manager, or a cost-based optimizer.

## 9. Java 17 Implementation

The Java implementation models enterprise partition governance.

### 9.1 Domain separation

The main domain types include:

- `Event`
- `Partition`
- `QueryPlan`
- `QueryResult`
- `RetentionPolicy`
- `MaintenanceRecord`
- `PartitionCatalog`

Records provide immutable event and query-result structures.

Enums represent partition states and maintenance operation types.

### 9.2 Retention policy

`RetentionPolicy` encapsulates the retention duration and calculates the appropriate cutoff.

Separating retention rules from the catalog makes the policy independently testable.

### 9.3 Catalog responsibilities

`PartitionCatalog` manages:

- Partition creation.
- Partition routing.
- Duplicate detection.
- Batch validation.
- Query planning.
- Result filtering.
- Retention.
- Maintenance auditing.

The synchronized insertion operations protect the in-memory catalog from concurrent modification through those operations.

The model does not replace database transactions or distributed locking.

### 9.4 Maintenance auditing

Each maintenance operation creates a `MaintenanceRecord`.

This provides a structured record of partition creation, index registration, and retention processing.

## 10. PostgreSQL Implementation

The PostgreSQL script implements actual declarative RANGE partitioning.

### 10.1 Parent table

The main table is:

`partition_lab.events`

It is partitioned using:

`PARTITION BY RANGE (event_date)`

The database performs physical row routing.

Applications insert into the parent table without selecting a child partition manually.

### 10.2 Child partitions

The partition creation function generates child tables with monthly boundaries.

The generated partition names follow:

`events_YYYY_MM`

For example:

`events_2026_03`

The child partition accepts dates from March 1, 2026, through dates before April 1, 2026.

### 10.3 Global uniqueness

PostgreSQL requires unique constraints on a partitioned table to include the partition key.

Consequently, the primary key is:

`PRIMARY KEY (event_id, event_date)`

This does not independently guarantee global uniqueness of `event_id`.

The implementation uses `event_registry` to enforce global event identifier uniqueness through a primary key.

The registration trigger executes within the same transaction as the parent-table insertion.

If insertion fails, the registry change also rolls back.

### 10.4 Indexing

The PostgreSQL implementation creates partitioned indexes on the parent table.

The indexes support:

- Customer and date filtering.
- Category and date filtering.
- Status and date filtering.
- Creation-time filtering.
- Amount filtering.

Indexes must be selected according to actual query patterns.

Excessive indexing increases storage requirements and write overhead.

### 10.5 Partition catalog

The `partition_catalog` table stores:

- Partition name.
- Lower boundary.
- Upper boundary.
- Creation timestamp.
- Last analysis timestamp.
- Lifecycle status.

This provides an operational inventory independent of the database's physical relation catalog.

### 10.6 Dynamic partition creation

`create_month_partition()` creates a partition using dynamically constructed SQL.

Identifiers are quoted through PostgreSQL's `%I` formatting mechanism.

Date boundaries are passed as values rather than concatenated into arbitrary SQL fragments.

An advisory transaction lock reduces the possibility of concurrent partition-creation attempts for the same name.

### 10.7 Partition maintenance

The script includes functions for:

- Creating monthly partitions.
- Creating a range of partitions.
- Inserting validated events.
- Applying retention.
- Analyzing partitions.
- Recording maintenance operations.

The retention function drops expired partitions and updates catalog records.

Because the operation is executed inside a transaction, a failure can roll back the associated database changes.

## 11. Partition Maintenance and Statistics

Partition maintenance must consider more than partition creation and deletion.

### 11.1 ANALYZE

`ANALYZE` collects statistics used by the PostgreSQL query planner.

These statistics help estimate:

- Number of matching rows.
- Value distributions.
- Selectivity of predicates.
- Appropriate access methods.

Accurate statistics are important for good execution plans.

### 11.2 VACUUM

`VACUUM` reclaims space occupied by dead tuples for reuse and performs other maintenance operations.

`VACUUM ANALYZE` combines vacuuming with statistics collection.

Dropping entire partitions can reduce the need for extensive row-level cleanup when historical data is removed in complete date ranges.

### 11.3 Monitoring

Important operational metrics include:

| Metric | Purpose |
|---|---|
| Partition count | Measures catalog growth |
| Row count | Tracks data distribution |
| Physical size | Identifies storage growth |
| Last analyzed time | Checks statistics freshness |
| Ingestion failures | Detects missing partitions |
| Query duration | Measures workload performance |
| Pruned partition count | Evaluates pruning effectiveness |
| Maintenance duration | Tracks operational overhead |

The PostgreSQL inventory view combines catalog metadata and estimated physical statistics.

PostgreSQL's `pg_stat_user_tables.n_live_tup` is an estimate, not an exact count.

## 12. Performance Analysis

Partitioning does not automatically make every query faster.

Performance depends on partition selection, data distribution, indexes, statistics, and query design.

### 12.1 Partition count

Too few partitions may create large physical relations.

Too many partitions increase planning, catalog, and maintenance overhead.

Monthly partitions are appropriate for the demonstration workload, but actual partition intervals should reflect data volume and query patterns.

### 12.2 Query complexity

For the in-memory implementations:

- Partition lookup through a hash map is approximately \(O(1)\) on average.
- Partition lookup through an ordered map is \(O(\log P)\).
- Partition planning is \(O(P)\).
- Row filtering is \(O(N_s)\), where \(N_s\) is the number of rows in selected partitions.
- Result sorting is \(O(R\log R)\), where \(R\) is the number of returned records.

For PostgreSQL, actual execution cost depends on the selected access paths, partition pruning, indexes, storage, and planner estimates.

### 12.3 Partition size

Partition sizes should be monitored.

Large partitions may increase maintenance duration and reduce the operational flexibility of retention.

Very small partitions can create excessive metadata and planning overhead.

### 12.4 Index trade-offs

Indexes improve selected read patterns but introduce:

- Additional disk consumption.
- Write amplification.
- Index maintenance overhead.
- Additional storage requirements.

A partitioned design should not automatically create every possible index on every child relation.

## 13. Failure Conditions and Data Integrity

The implementations demonstrate several failure scenarios.

| Failure | Expected handling |
|---|---|
| Missing partition | Reject insertion |
| Duplicate event ID | Reject insertion |
| Invalid date | Reject input |
| Negative amount | Reject input |
| Empty category | Reject input |
| Invalid query interval | Reject query |
| Invalid retention duration | Reject configuration |
| Concurrent partition creation | Coordinate creation |
| Expired partition | Apply retention policy |
| Incomplete statistics | Schedule analysis |

### 13.1 Missing partitions

An ingestion process may fail when records arrive for a period whose partition has not been created.

Production systems should create future partitions ahead of time.

A default partition can be introduced when operational requirements justify it, but unexpected rows should be monitored and redistributed promptly.

### 13.2 Late-arriving records

Historical events can arrive after their original partition has been retired.

The ingestion process must determine whether the data should be rejected, restored into an archival structure, or inserted after recreating the required partition.

### 13.3 Transaction boundaries

Partition creation, metadata updates, and event insertion should use appropriate transaction boundaries.

A failed maintenance operation must not leave the partition catalog inconsistent with the actual relations.

### 13.4 Global uniqueness

Partitioned primary-key restrictions are important when designing identifiers.

A globally unique identifier registry or a suitable globally unique key-generation strategy may be required.

The PostgreSQL implementation uses a separate registry.

## 14. Security Considerations

Partition management introduces operational and database security requirements.

Important controls include:

- Restricting partition creation privileges.
- Restricting partition deletion privileges.
- Separating application and maintenance roles.
- Validating date boundaries.
- Safely quoting dynamically generated SQL identifiers.
- Using parameterized queries for data values.
- Auditing retention operations.
- Protecting archived data.
- Restricting access to maintenance metadata.
- Verifying backups before destructive operations.

Application users should generally receive permission to insert and query business data without receiving unrestricted DDL privileges.

Partition maintenance should run through a controlled database role.

## 15. Implementation Differences

The five implementations intentionally address different system responsibilities.

| Concern | Python | JavaScript | C++17 | Java 17 | PostgreSQL |
|---|---|---|---|---|---|
| Partition representation | Dictionary | Map | Ordered map | TreeMap | Child tables |
| Routing | Application | Application | Application | Application | Database |
| Pruning | Interval overlap | Query planner simulation | Query engine | Query service | Query optimizer |
| Ingestion | Batch validation | Async workers | Batch insertion | Synchronized service | SQL transactions |
| Retention | Catalog removal | Event-driven removal | Catalog removal | Policy-driven removal | DROP partition |
| Reporting | JSON | JSON | Console | Maintenance records | SQL views |
| Storage | Memory | Memory | Memory | Memory | Persistent database |

The first four implementations simulate partition behavior.

PostgreSQL performs actual physical table partitioning, query planning, index management, and partition pruning.

## 16. Execution

### Python

Save the first implementation as `partition_strategy.py`.

Run:

`python partition_strategy.py`

The program creates `partition_report.json` in the current directory.

### JavaScript

Save the second implementation as `partition_strategy.js`.

Run:

`node partition_strategy.js`

The program creates `partition_report.json` in the current directory.

### C++17

Save the third implementation as `partition_strategy.cpp`.

Compile:

`g++ -std=c++17 -O2 -Wall -Wextra -pedantic partition_strategy.cpp -o partition_strategy`

Run:

`./partition_strategy`

### Java 17

Save the fourth implementation as `PartitionGovernance.java`.

Compile:

`javac PartitionGovernance.java`

Run:

`java PartitionGovernance`

### PostgreSQL

Save the fifth implementation as `partition_strategy.sql`.

Execute:

`psql -U postgres -d postgres -f partition_strategy.sql`

The script creates the `partition_lab` schema and its partition-management objects.

The maintenance and retention examples operate on the sample data created by the script.

## 17. Practical Limitations

The application implementations are simulations and do not provide the complete behavior of a production relational database.

In particular:

- They do not implement physical page storage.
- They do not implement disk-based indexing.
- Their query planners use simplified interval-overlap rules.
- Their memory usage grows with stored records.
- Their concurrency models are not equivalent to database isolation.
- Their size estimates are approximate.

The PostgreSQL implementation provides actual database partitioning but is still a demonstration environment.

Its global event registry introduces additional write operations. A production design must also consider registry cleanup, archival consistency, backup recovery, and concurrent maintenance.

Retention operations are destructive and should be protected by appropriate authorization, auditing, and recovery procedures.

## 18. Technical Outcomes

The implementations establish the following engineering distinctions:

- Partitioning determines how data is physically divided.
- Partition routing determines where inserted records belong.
- Partition pruning determines which partitions a query must examine.
- Indexing improves access within selected relations.
- Statistics help the optimizer estimate query costs.
- Maintenance preserves partition structure and operational health.
- Retention controls the lifecycle of historical data.
- Archival preserves data that should leave the active partition hierarchy.

These mechanisms work together, but they solve separate database-management problems.
