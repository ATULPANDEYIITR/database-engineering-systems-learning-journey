# PostgreSQL Partitioning: Range, List, and Hash Partitioning

## 1. Partitioning Concepts

Partitioning divides a large logical database table into smaller physical tables called partitions. Applications continue interacting with the parent table while the database manages record placement and partition access.

Partitioning is useful when a table contains substantial volumes of data and queries frequently access identifiable subsets of that data.

The principal objectives are:

- Reduce the amount of data scanned by suitable queries.
- Improve data organization and maintenance.
- Support retention and archival operations.
- Distribute records across physical partitions.
- Improve operational management of large tables.
- Support workload isolation through appropriate partition design.

Partitioning does not automatically improve every query. Its effectiveness depends on partition-key selection, query predicates, partition count, indexes, data distribution, and execution plans.

## 2. Partitioning Architecture

The implementations use three distinct partitioning strategies.

| Strategy | Partition assignment | Typical application |
|---|---|---|
| Range | Value falls within a specified interval | Orders, transactions, time-series records |
| List | Value belongs to a predefined collection | Regions, departments, product categories |
| Hash | Hash-derived remainder identifies a partition | Tenant records, uniformly distributed workloads |

The logical relationship is:

Parent Table
    |
    +-- Partition 1
    +-- Partition 2
    +-- Partition 3
    +-- Default Partition (where supported)

The parent table represents the logical dataset. Individual partitions contain the actual records.

## 3. Range Partitioning

Range partitioning divides records according to ordered intervals.

For example, an order-management system can organize orders by order identifier or transaction date.

A date-based design can use monthly intervals:

| Partition | Lower boundary | Upper boundary |
|---|---|---|
| January 2026 | 2026-01-01 | 2026-02-01 |
| February 2026 | 2026-02-01 | 2026-03-01 |
| March 2026 | 2026-03-01 | 2026-04-01 |

The lower boundary is inclusive and the upper boundary is exclusive.

A record dated 2026-02-15 belongs to the February partition.

A record dated 2026-03-01 belongs to the March partition.

This boundary convention prevents overlapping intervals.

### 3.1 Range Partition Mechanics

The Python implementation defines lower and upper boundaries and checks for overlapping partitions before registration.

The JavaScript implementation uses numeric interval validation and identifies partitions through a routing operation.

The C++ implementation uses ordered boundary comparisons and an explicit partition lookup.

The Java implementation separates interval validation from repository management through the `RangePolicy` class.

The PostgreSQL implementation uses native declarative partitioning with `PARTITION BY RANGE`.

### 3.2 Partition Pruning

Partition pruning eliminates partitions that cannot contain records satisfying a query condition.

For example, a query requesting February 2026 orders should not need to scan January or March partitions.

The database evaluates the query predicate against partition boundaries.

The Python, C++, and Java implementations also provide range-pruning functions that return the potentially relevant partitions.

A range query covering multiple intervals selects every partition that overlaps the requested interval.

The pruning operation must consider both interval boundaries correctly.

### 3.3 Default Partitions

A default partition stores records that do not match any explicitly defined partition.

For example, a May order can be placed in a default partition when the monthly partition definitions only cover January through April.

Default partitions improve operational resilience but require monitoring.

They can accumulate unexpected records when scheduled partition creation fails.

In PostgreSQL, adding a new partition whose range overlaps records already stored in the default partition requires resolving those conflicting records first.

## 4. List Partitioning

List partitioning assigns records according to explicit values.

A geographical customer-management system provides a practical example.

| Partition | Region values |
|---|---|
| North | NORTH, NORTH_EAST |
| South | SOUTH |
| West | WEST |
| East | EAST |
| Other | Remaining regions |

A customer with region `NORTH` is assigned to the North partition.

A customer with region `CENTRAL` is assigned to the default partition.

### 4.1 List Partition Mechanics

List partitioning is appropriate when the partition key contains a limited number of meaningful categories.

The Python implementation stores category values in immutable tuples.

The JavaScript implementation uses `Set` collections for membership testing.

The C++ implementation uses `std::set` to maintain unique partition values.

The Java implementation uses immutable sets through `Set.copyOf`.

The PostgreSQL implementation uses `PARTITION BY LIST`.

### 4.2 Validation

List partition definitions must not assign the same value to multiple partitions.

The implementations reject duplicate values during partition registration.

This prevents ambiguous routing.

A default partition can capture values not explicitly assigned to another partition.

### 4.3 Practical Considerations

List partitioning is useful when category-specific queries are common.

It can also support administrative operations that affect particular regions or organizational units.

It is less suitable when the partition key has millions of distinct values or changes frequently.

## 5. Hash Partitioning

Hash partitioning distributes records through a deterministic hash calculation.

The partition is selected using:

`partition_number = hash(partition_key) MOD modulus`

For four partitions, the remainder determines the destination.

| Remainder | Destination |
|---|---|
| 0 | Partition 0 |
| 1 | Partition 1 |
| 2 | Partition 2 |
| 3 | Partition 3 |

The database determines the actual hash calculation according to its partitioning implementation.

The simplified Python and JavaScript models use deterministic hash functions. The C++ and Java examples use integer remainder calculations to demonstrate the routing mechanism.

These application-level calculations are educational models, not replacements for PostgreSQL's native hash implementation.

### 5.1 Hash Partition Mechanics

The hash strategy does not require explicitly defining every possible key value.

A tenant-management system can distribute customer records across several partitions without maintaining geographical or numerical ranges.

The PostgreSQL implementation creates four partitions using modulus four and remainders zero through three.

Every valid tenant key maps to one partition.

### 5.2 Distribution Characteristics

Hash partitioning is useful for distributing records when:

- The partition key has many distinct values.
- Workloads are spread across different keys.
- Range-based access is not the primary requirement.
- A relatively uniform distribution is desirable.

Hash partitioning does not guarantee perfectly equal partition sizes.

Data skew, uneven access patterns, and partition-key selection influence actual distribution.

Changing the number of hash partitions can require substantial data redistribution.

## 6. Choosing a Partitioning Strategy

| Design requirement | Suitable strategy | Reason |
|---|---|---|
| Historical transaction records | Range | Supports date-based retention and queries |
| Geographic customer records | List | Supports explicit regional grouping |
| Multi-tenant event storage | Hash | Distributes tenant records |
| Monthly financial reports | Range | Restricts queries to relevant periods |
| Department-specific datasets | List | Groups records by department |
| High-cardinality tenant identifiers | Hash | Avoids maintaining individual partitions for every tenant |

The partition key should reflect actual query patterns and data-management requirements.

A partitioning strategy should not be selected solely because a table is large.

## 7. Python Implementation

The Python file implements a reusable partition-management simulator.

### 7.1 Domain Model

The principal components are:

| Component | Responsibility |
|---|---|
| `PartitionType` | Identifies the partitioning strategy |
| `Partition` | Stores partition boundaries and configuration |
| `Record` | Represents a stored record |
| `PartitionManager` | Controls partition registration and operations |
| `PartitionError` | Represents partition-related failures |
| `stable_hash` | Produces deterministic hash values |

The implementation uses dataclasses for structured records and partitions.

Dictionaries provide partition storage and direct record lookup.

Sets and immutable tuples support category validation.

### 7.2 Operations

The simulator supports:

- Partition registration.
- Record insertion.
- Record lookup.
- Conditional querying.
- Record migration.
- Record deletion.
- Range partition pruning.
- Partition statistics.
- JSON export and import.

The `record_index` dictionary provides direct record-to-partition lookup.

This avoids scanning every partition during individual record retrieval.

### 7.3 Validation and Failure Handling

The implementation rejects:

- Duplicate partition names.
- Overlapping range partitions.
- Duplicate list values.
- Invalid hash configurations.
- Duplicate record identifiers.
- Null partition keys.
- Invalid range-query intervals.
- Missing partitions when no default exists.

The built-in assertions verify routing, duplicate detection, record deletion, and partition boundaries.

### 7.4 Persistence

JSON export provides a simple demonstration of data serialization.

A temporary file is written before replacement of the destination file.

This reduces the risk of leaving a partially written destination file during normal filesystem failures.

The simulator does not provide database-grade concurrent transactions or crash recovery.

## 8. JavaScript Implementation

The JavaScript file uses an event-driven architecture.

### 8.1 Event-Driven Partition Management

The `PartitionEngine` class extends Node.js `EventEmitter`.

It produces events for:

- Partition creation.
- Record insertion.
- Batch insertion.
- Record migration.
- Record deletion.

This separates partition-management operations from monitoring and reporting behavior.

Event consumers can observe storage activity without being embedded in the routing logic.

### 8.2 Map-Based Storage

The implementation uses:

- `Map` for partition definitions.
- `Map` for partition records.
- `Map` for record-to-partition indexing.
- `Set` for list partition membership.

The record index provides efficient access to the partition containing an individual record.

### 8.3 Asynchronous Batch Operations

The `insertBatch` method validates the complete input before writing records.

It prepares all partition destinations and rejects duplicate identifiers before committing the batch.

This prevents ordinary validation failures from creating partially inserted batches.

The example is single-process and does not provide database-level concurrency isolation.

### 8.4 Event Processing and Error Handling

The demonstration registers event listeners and executes asynchronous batch insertion.

Errors are caught at the application entry point.

The implementation also demonstrates rejection of invalid partition definitions and invalid partition keys.

## 9. C++17 Implementation

The C++ implementation provides a storage-engine perspective.

### 9.1 Domain Types

The main components are:

| Component | Responsibility |
|---|---|
| `PartitionType` | Identifies partition strategy |
| `Record` | Stores record information |
| `Partition` | Represents partition metadata |
| `PartitionEngine` | Controls routing and storage |
| `PartitionStats` | Represents operational statistics |
| `PartitionException` | Reports validation and routing failures |

### 9.2 STL Data Structures

The implementation uses:

- `std::map` for ordered partition storage.
- `std::map` for records within partitions.
- `std::unordered_map` for direct record lookup.
- `std::set` for list partition values.
- `std::vector` for query results and statistics.

Ordered maps provide deterministic traversal.

The unordered record index supports average constant-time lookup.

### 9.3 Record Migration

When a record's partition key changes, its destination must be recalculated.

The engine retrieves the existing record, identifies its new partition, updates its key, and adjusts the storage index.

This operation illustrates why partition-key updates are more complex than ordinary field updates.

The in-memory implementation does not provide rollback for hardware or process failures.

A production storage engine would require transaction management, concurrency controls, durable storage, and recovery mechanisms.

### 9.4 Performance

The implementation uses direct record indexing to avoid searching every partition for individual records.

Range pruning checks partition boundaries before accessing records.

For P partitions and N records, routing through a linear partition search has O(P) complexity.

Direct record lookup through the unordered index has average O(1) complexity.

## 10. Java 17 Implementation

The Java implementation represents an enterprise partition-governance architecture.

### 10.1 Domain Separation

The design separates partition policies from repository operations.

`PartitionPolicy` defines the common policy contract.

Three implementations provide strategy-specific behavior:

- `RangePolicy`
- `ListPolicy`
- `HashPolicy`

The `PartitionRepository` manages partition registration, routing, record storage, migration, and querying.

This separation allows validation rules to remain independent of repository storage operations.

### 10.2 Immutable Data Structures

The implementation uses Java records for:

- `DataRecord`
- `PartitionStatistics`
- `QueryPlan`

The `ListPolicy` stores an immutable set.

Immutable records reduce accidental modification of important data structures.

The partition repository itself remains mutable because it manages operational state.

### 10.3 Enterprise Operations

The repository supports:

- Batch insertion.
- Record lookup.
- Record migration.
- Deletion.
- Query-plan generation.
- Partition statistics.
- Policy validation.

Streams provide filtering and reporting operations.

The explicit `QueryPlan` records which partitions are selected for a range query.

### 10.4 Validation and Failure States

The Java implementation checks:

- Invalid range boundaries.
- Conflicting list definitions.
- Duplicate hash remainders.
- Inconsistent hash moduli.
- Duplicate record identifiers.
- Missing records.
- Missing default partitions.

The batch insertion operation validates every record before applying changes.

This provides application-level atomicity for ordinary validation errors, but not for every possible runtime or process failure.

## 11. PostgreSQL Declarative Partitioning

The PostgreSQL file demonstrates actual database-managed partitioning.

Unlike the in-memory implementations, PostgreSQL performs physical record routing through native partitioned tables.

### 11.1 Schema Design

The `partition_lab` schema contains three primary partitioned datasets.

| Parent table | Strategy | Partition key |
|---|---|---|
| `sales_orders` | RANGE | `order_date` |
| `regional_customers` | LIST | `region` |
| `tenant_events` | HASH | `tenant_id` |

Each parent table defines its own columns and constraints.

The database routes inserts to the appropriate child partition.

### 11.2 Range Table

The `sales_orders` table uses monthly date partitions.

The monthly partitions cover January through April 2026.

The default partition captures dates outside the defined intervals.

The table also includes constraints on transaction amounts and order status.

An index on customer identifiers supports customer-related lookups.

A composite index supports status and date filtering.

### 11.3 List Table

The `regional_customers` table uses explicit geographical categories.

The default partition captures unclassified regions.

The design uses a composite uniqueness constraint on `customer_id` and `region`.

PostgreSQL requires partitioned-table unique and primary-key constraints to include all partition-key columns.

This requirement is important when designing identifiers and uniqueness rules for partitioned tables.

### 11.4 Hash Table

The `tenant_events` table uses four hash partitions.

The modulus is four, and each partition has a distinct remainder.

The event table stores structured JSONB data.

A GIN index supports suitable JSONB searches.

An index on event time supports chronological access.

## 12. Database Query Processing

### 12.1 Partition Pruning

The SQL file includes queries with explicit partition-key predicates.

PostgreSQL can eliminate partitions that cannot contain matching records.

The `EXPLAIN (ANALYZE, BUFFERS)` statements provide execution-plan and runtime information.

Partition pruning and index usage are separate mechanisms.

Pruning determines which partitions must be considered.

Indexes help locate records within the selected partitions.

### 12.2 Physical Partition Identification

The `tableoid` system column identifies the physical relation containing a row.

Grouping records by `tableoid` provides an operational view of data distribution.

The `partition_inventory` view uses PostgreSQL catalog information to report partition names, bounds, and storage sizes.

### 12.3 Aggregation

The monthly sales report groups orders by transaction month.

The tenant event report uses a common table expression to calculate event counts and identify security alerts.

These queries demonstrate how logical parent tables can support reporting across multiple physical partitions.

## 13. Partition Maintenance

Partition management requires ongoing operational controls.

Typical activities include:

- Creating partitions before expected data arrival.
- Monitoring default partition growth.
- Checking partition sizes.
- Reviewing partition pruning.
- Archiving expired data.
- Detaching obsolete partitions.
- Removing partitions after archival verification.
- Maintaining indexes and statistics.

The PostgreSQL procedure `create_sales_month_partition` demonstrates dynamic creation of future monthly partitions.

The procedure checks whether the requested partition already exists.

It also illustrates an important operational restriction: a default partition must not contain records conflicting with a newly created partition's boundaries.

The retention example demonstrates detaching an old partition before deleting it.

Partition deletion should not occur without checking archival requirements and dependencies.

## 14. Database Integrity and Security

Partitioning does not replace database integrity controls.

The SQL implementation uses:

- `CHECK` constraints.
- `UNIQUE` constraints.
- Identity columns.
- Foreign-key-compatible relational design principles.
- Database transactions.
- Audit triggers.
- Indexes.
- Catalog-based inspection.

The audit trigger records insert, update, and delete operations on the sales-order parent table.

The application-level examples validate keys and record identifiers before routing.

In a production environment, additional controls should include:

- Least-privilege database roles.
- Restricted schema modification permissions.
- Parameterized SQL.
- Auditing of partition-management operations.
- Monitoring of default partitions.
- Controlled archival procedures.
- Backup and recovery testing.

Partition names and dynamic SQL identifiers must be validated before being incorporated into database statements.

The PostgreSQL procedure uses identifier formatting for generated partition names.

## 15. Important Technical Distinctions

Partitioning and indexing solve different problems.

| Mechanism | Main purpose |
|---|---|
| Partitioning | Divides a logical table into physical segments |
| Indexing | Accelerates record lookup |
| Partition pruning | Eliminates irrelevant partitions |
| Replication | Maintains additional copies of data |
| Sharding | Distributes data across separate database instances or nodes |
| Archiving | Moves historical data to a retention or storage destination |

A partitioned table does not automatically distribute data across multiple database servers.

Native PostgreSQL partitioning is primarily a table-management and query-planning mechanism within a PostgreSQL database system.

Hash partitioning is not equivalent to distributed hashing across independent servers.

## 16. Performance and Scalability Considerations

Partitioning introduces management overhead.

A large number of small partitions can increase planning costs and administrative complexity.

Partition selection should be based on workload characteristics rather than arbitrary table sizes.

Important considerations include:

- Number of partitions.
- Average partition size.
- Data skew.
- Partition-key selectivity.
- Index size.
- Query frequency.
- Insert frequency.
- Retention requirements.
- Partition creation schedules.
- Maintenance and vacuum operations.

Range partitioning is particularly useful for time-based retention.

List partitioning is appropriate for stable business categories.

Hash partitioning is useful for distributing high-cardinality keys.

A partitioning design should be evaluated using actual execution plans and representative workloads.

## 17. Limitations of the Demonstrations

The Python, JavaScript, C++, and Java implementations are in-memory educational models.

They demonstrate partition configuration, routing, validation, record migration, pruning, and statistics.

They do not implement:

- Durable database storage.
- Multi-process concurrency control.
- Database transaction isolation.
- Crash recovery.
- Replication.
- Distributed partition movement.
- Database-grade locking.
- Automatic index maintenance.

Their hash implementations also differ from PostgreSQL's native hash partitioning algorithm.

The PostgreSQL implementation uses native declarative partitioning and therefore provides the database-level behavior.

The three strategies are modeled independently because each requires different routing and validation rules.

## 18. Execution and Verification

### Python

Run the complete script using Python 3.10 or later.

The script uses standard-library modules only.

It executes assertions before demonstrating partition operations.

### JavaScript

Run the file using Node.js 18 or later.

The implementation uses Node.js standard-library modules.

Its asynchronous batch insertion demonstrates validation before committing writes.

### C++17

Compile with a C++17-compatible compiler.

The program uses the C++ standard library and does not require external dependencies.

### Java 17

Compile the source file using Java 17.

The program uses records, streams, collections, interfaces, and immutable data structures.

### PostgreSQL

Execute the SQL script against a PostgreSQL database with schema-creation privileges.

The script creates the schema, partitioned tables, partitions, indexes, procedures, functions, triggers, and sample records.

The database must support declarative partitioning and the catalog functions used in the reporting queries.

## 19. Technical Relationship Across Implementations

| Capability | Python | JavaScript | C++17 | Java 17 | PostgreSQL |
|---|---|---|---|---|---|
| Range routing | Yes | Yes | Yes | Yes | Native |
| List routing | Yes | Yes | Yes | Yes | Native |
| Hash routing | Yes | Yes | Yes | Yes | Native |
| Default partition | Yes | Yes | Yes | Yes | Yes |
| Partition pruning | Yes | Yes | Yes | Yes | Query planner |
| Record migration | Yes | Yes | Yes | Yes | Database-managed DML |
| Batch validation | Import validation | Yes | Not included | Yes | Transactions |
| Statistics | Yes | Yes | Yes | Yes | Catalog queries |
| Persistence | JSON | JSON export | In-memory | In-memory | Durable database |

The five implementations demonstrate different engineering perspectives on the same partitioning problem.

Python emphasizes simulation and validation.

JavaScript emphasizes event-driven operations and asynchronous batch processing.

C++17 emphasizes data structures and storage-engine behavior.

Java 17 emphasizes enterprise policy separation and domain modeling.

PostgreSQL demonstrates native physical partitioning, query pruning, database constraints, and maintenance operations.
