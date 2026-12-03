# Index Optimization: Selectivity, Composite Indexes and Covering Indexes

## 1. Technical Scope

Index optimization improves database query performance by reducing unnecessary row examination, minimizing data-page access, and selecting appropriate index structures for frequently executed queries.

This implementation examines three closely related concepts:

1. **Selectivity:** The proportion of table rows expected to satisfy a predicate.
2. **Composite indexes:** Index structures containing multiple ordered key columns.
3. **Covering indexes:** Indexes containing the columns required to execute a query without retrieving additional table data when the database's visibility and execution conditions permit it.

The five implementations model an order-management database containing one million logical orders, multiple tenants, customers, transaction statuses, timestamps, and monetary values.

The implementations provide index evaluation, workload analysis, composite index suggestions, covering-index detection, validation, and database governance.

## 2. Selectivity

Selectivity describes how effectively a predicate reduces the number of rows examined.

For a table containing \(N\) rows:

\[
S = \frac{\text{Matching Rows}}{\text{Total Rows}}
\]

Estimated matching rows are:

\[
R = N \times S
\]

For an equality predicate on a uniformly distributed, non-null column:

\[
S_{\text{equality}} \approx \frac{1}{D}
\]

Where \(D\) represents the number of distinct values.

When null values are present, a simplified estimate becomes:

\[
S_{\text{equality}} =
\frac{1-f_{\text{null}}}{D}
\]

For a range predicate, selectivity depends on the proportion of the column's value distribution covered by the requested range.

For example, a date range covering approximately five percent of the date distribution has an estimated selectivity of:

\[
S_{\text{range}} = 0.05
\]

A query involving multiple predicates can be estimated using:

\[
S_{\text{combined}} =
S_1 \times S_2 \times \cdots \times S_n
\]

This calculation assumes statistical independence between predicates.

That assumption is important. Real database columns may be correlated. For example, a particular tenant may use only a subset of available order statuses. Multiplying independent selectivity estimates can therefore underestimate or overestimate matching rows.

PostgreSQL uses collected statistics, histograms, most-common-value information, and other planner information to improve its estimates.

### Selectivity interpretation

| Selectivity | Interpretation |
|---|---|
| 0.0001 | Very selective |
| 0.001 | Highly selective |
| 0.01 | Selective |
| 0.10 | Moderate |
| 0.50 | Low |
| 1.00 | No filtering |

These are illustrative categories rather than universal optimizer thresholds.

### Practical implications

A highly selective predicate can make an index useful because relatively few rows need to be retrieved.

A low-selectivity predicate may cause a sequential scan to be more efficient, particularly when many table rows must be returned.

An index is not automatically beneficial merely because a query contains a WHERE condition.

## 3. Composite Indexes

A composite index contains multiple key columns in a defined order.

Consider:

`orders(tenant_id, status, created_at)`

The index organizes entries using the following logical hierarchy:

1. `tenant_id`
2. `status`
3. `created_at`

The index supports efficient searches using the leading column and qualifying prefixes.

For example:

| Query predicates | Expected usefulness |
|---|---|
| tenant_id | Supported |
| tenant_id, status | Supported |
| tenant_id, status, created_at | Supported |
| status only | Generally not supported by the leading prefix |
| created_at only | Generally not supported by the leading prefix |
| tenant_id, created_at | Can use the tenant prefix; date filtering may require additional examination |

The leftmost-prefix principle is fundamental to B-tree index design.

### Equality and range ordering

A common design approach is:

- Equality columns first.
- Range columns after equality columns.
- Projection-only columns considered for INCLUDE.

For example:

`(tenant_id, status, created_at)`

The corresponding query is:

SELECT customer_id, total_amount, created_at
FROM index_lab.orders
WHERE tenant_id = 10
  AND status = 'COMPLETED'
  AND created_at >= TIMESTAMPTZ '2025-03-01 00:00:00+00'
ORDER BY created_at;


The first two predicates constrain equality keys. The timestamp predicate applies a range condition to the next key.

Once a range condition is encountered, subsequent key columns generally cannot further narrow the contiguous B-tree search interval in the same way as preceding equality columns.

They may still provide filtering, ordering, or retrieval benefits.
Column ordering considerations
The correct order depends on the workload rather than simply choosing the column with the highest number of distinct values.

Important considerations include:
- Equality predicates.
- Range predicates.
- Query frequency.
- Combined column distributions.
- Ordering requirements.
- Index size.
- Write frequency.
- Other queries using the same index.
An index designed for one query may also support several other queries.
4. Covering Indexes
A covering index contains all columns needed by a particular query.

A query generally requires:
1. Columns used in predicates.
2. Columns returned in the SELECT list.
3. Columns needed for ordering.
A covering index may eliminate additional table access.

PostgreSQL supports non-key included columns using INCLUDE.

Example:
CREATE INDEX idx_orders_covering
ON index_lab.orders (
    tenant_id,
    status,
    created_at
)
INCLUDE (
    customer_id,
    total_amount
);


The distinction between key and included columns is important.
Property	Key columns	Included columns
Search ordering	Yes	No
B-tree navigation	Yes	No
Can support key predicates	Yes	No
Can provide projected values	Yes	Yes
Contributes to index size	Yes	Yes
Included in B-tree key comparison	Yes	No

Index-only scans
A covering index can make an index-only scan possible.

An index-only scan does not guarantee that the database will avoid every heap-page access.

PostgreSQL must also establish tuple visibility. Its visibility map helps determine whether heap access can be skipped.

Consequently, an index-only scan may still perform heap fetches.

The following command helps inspect the actual execution behavior:

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
Covering-index tradeoffs
Covering indexes can reduce data-page access and improve read-heavy workloads.

They also introduce costs:
- Increased index storage.
- Additional INSERT maintenance.
- Additional UPDATE maintenance when indexed or included values change.
- More cache consumption.
- Potentially greater write amplification.
- Additional vacuum and maintenance considerations.
A covering index should therefore be justified by measured query workload.
5. Four Different Index Design Decisions
Design decision	Main objective
Selectivity analysis	Estimate how many rows satisfy predicates
Composite indexing	Improve access using multiple ordered search keys
Covering indexing	Reduce additional data retrieval
Workload optimization	Balance read performance, write cost, and storage

These decisions are related but not interchangeable.

A highly selective query may benefit from a simple index.

A query with several equality and range predicates may benefit from a composite index.

A query returning a small set of columns may benefit from a covering index.

A workload containing many different queries requires broader index design rather than optimizing one query in isolation.
6. System Architecture
The five implementations use a common logical domain.
Database Table
      |
      v
Column Statistics
      |
      v
Query Workload
      |
      v
Predicate Analysis
      |
      v
Selectivity Estimation
      |
      v
Composite Index Matching
      |
      v
Covering Index Evaluation
      |
      v
Estimated Cost Calculation
      |
      v
Workload Prioritization
      |
      v
Index Recommendation
      |
      v
Validation and Governance
      |
      v
Execution Plan Inspection


The index recommendation is an analytical result. It is not an automatic guarantee that a database will choose that index.

The database optimizer makes the final execution decision using its own statistics, cost parameters, available access paths, and execution requirements.
7. Python Implementation
File: index_optimization.py

The Python implementation provides a complete simulation of index-design decisions.
Main components
Component	Responsibility
ColumnStats	Stores column distribution statistics
Predicate	Represents equality and range conditions
Query	Models a database query
IndexDefinition	Represents index keys and included columns
Table	Maintains table metadata
SelectivityEstimator	Estimates predicate selectivity
IndexOptimizer	Evaluates index compatibility
WorkloadAnalyzer	Evaluates multiple queries
IndexMaintenance	Registers and removes indexes

Execution workflow
The script creates an order table containing one million logical records.

It registers three indexes:
- Tenant, status, and timestamp composite index.
- Customer index.
- Status index.
Four representative queries are evaluated.

For every query, the implementation calculates:
- Selectivity.
- Estimated matching rows.
- Matching index prefixes.
- Covering-index availability.
- Ordering compatibility.
- Estimated index cost.
- Comparative optimization score.
The index suggestion mechanism places equality columns before range columns and uses additional projected columns as included columns.

The script also validates duplicate index names, missing columns, invalid statistics, and invalid query frequencies.
Cost model
The Python implementation uses a simplified comparative model:
\[
C_{\text{scan}} = N
\]

\[
C_{\text{index}} =
1 + 3K + R \times F
\]

Where:
- \(N\) is the number of table rows.
- \(K\) is the number of index key columns.
- \(R\) is the estimated number of matching rows.
- \(F\) is a retrieval-cost factor.
The retrieval factor is lower for covering indexes.

This is an educational cost approximation, not PostgreSQL's internal cost formula.
8. JavaScript Implementation
File: index-optimization.js

The JavaScript implementation adopts an event-driven service architecture.

Its principal components are:
- ColumnStatistics
- IndexDefinition
- QueryRequest
- SelectivityEngine
- IndexEvaluator
- IndexOptimizationService
The service extends Node.js EventEmitter.

It publishes events when:
- An index is registered.
- Query optimization completes.
The asynchronous optimize() method provides an integration boundary for query telemetry and workload processing.

Promise.all() allows independent workload requests to be evaluated concurrently.
Data structures
The implementation uses:
- Map for index catalogs and column statistics.
- Set for unique column collections.
- Immutable object properties for domain definitions.
- EventEmitter for lifecycle notifications.
- Promises for asynchronous workload operations.
The evaluator checks the leftmost-prefix requirement and determines whether an index covers the requested projection.

Duplicate index registrations and unknown columns are rejected.

The implementation uses a single-threaded Node.js execution model. Promise-based processing does not imply parallel CPU execution.
9. C++17 Implementation
File: index_optimization.cpp

The C++ implementation emphasizes a repository-style catalog and governance engine for database indexes.

Its primary components are:
- TableCatalog
- ColumnStats
- IndexDefinition
- SelectivityEstimator
- IndexGovernanceEngine
- WorkloadAnalyzer
The TableCatalog maintains column and index metadata.

The governance engine validates queries, evaluates candidate indexes, checks covering eligibility, and ranks recommendations.

The implementation uses:
- unordered_map for column metadata.
- vector for ordered index keys.
- set for projected-column uniqueness.
- STL algorithms for sorting and filtering.
- Exceptions for validation failures.
Composite-index ordering is retained in a vector because index key order is semantically important.

The engine distinguishes an unusable index from a usable index with a relatively high estimated cost.

The program also checks invalid queries and demonstrates index suggestion generation.
10. Java 17 Implementation
File: IndexOptimizationEngine.java

The Java implementation models index optimization as an enterprise service.

Its architecture separates:
- Domain definitions.
- Table catalog management.
- Selectivity calculation.
- Index evaluation.
- Governance validation.
- Workload reporting.
Java records provide immutable definitions for queries, predicates, index structures, statistics, and evaluation results.

The TableCatalog manages metadata and prevents duplicate index registration.

SelectivityService handles statistical estimation.

IndexGovernanceService evaluates index compatibility and produces index suggestions.

WorkloadService evaluates multiple queries and generates a workload report.

The implementation uses Java collections and streams to filter and rank index candidates.

Custom exceptions distinguish optimization failures from governance-policy violations.

The program uses Java 17 language features and does not require external dependencies.
11. PostgreSQL Implementation
File: index_optimization.sql

The PostgreSQL implementation provides the relational model and executable database operations.

It creates the index_lab schema.
Relational entities
Table	Purpose
orders	Transactional order records
column_statistics	Column distribution metadata
query_workload	Registered database queries
index_catalog	Index definitions and state
index_recommendations	Recommendation history
index_governance	Index creation policies
repositories	Supporting repository metadata

Important PostgreSQL mechanisms
Primary keys and foreign keys

Identity columns provide primary keys. Recommendation records reference workload records using foreign keys.

CHECK constraints

The schema restricts invalid status values, negative monetary amounts, invalid selectivity values, and unsupported recommendation states.

Composite indexes

The script creates:

(tenant_id, status, created_at)

This supports the principal tenant-specific order retrieval workload.

Covering indexes

PostgreSQL's INCLUDE mechanism adds non-key columns to an index.

Functions

estimate_selectivity() calculates a simplified estimate using registered column statistics.

match_index_prefix() evaluates compatibility with the ordered key structure.

evaluate_query() produces candidate index evaluation results.

Stored procedure

process_workload() processes registered queries and stores their latest recommendations.

Trigger

validate_index_catalog() applies governance limits before index-catalog changes.

Views

index_eligibility provides a combined view of queries, registered indexes, and their compatibility.

Transactions

Workload processing is executed inside a transaction.
PostgreSQL statistics
The catalog tables contain educational statistics.

They are not substitutes for PostgreSQL's internal optimizer statistics.

The database also executes ANALYZE to update actual planner statistics.

Actual query plans are inspected using:

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)

The execution plan is more authoritative than the educational cost model when evaluating real query performance.
12. Worked Composite-Index Scenario
Consider a transaction table with:
Column	Distinct values
order_id	1,000,000
tenant_id	500
customer_id	100,000
status	5
created_at	3,650
total_amount	50,000

The workload frequently executes:
SELECT
    customer_id,
    total_amount,
    created_at
FROM index_lab.orders
WHERE tenant_id = 10
  AND status = 'COMPLETED'
  AND created_at >= TIMESTAMPTZ '2025-03-01 00:00:00+00'
ORDER BY created_at;


Using simplified uniform-distribution assumptions:
\[
S_{\text{tenant}} = \frac{1}{500}
\]

\[
S_{\text{status}} = \frac{1}{5}
\]

Assuming the date range covers five percent of the distribution:
\[
S_{\text{date}} = 0.05
\]

Combined estimated selectivity:
\[
S =
\frac{1}{500}
\times
\frac{1}{5}
\times
0.05
\]

\[
S = 0.00002
\]

For one million rows:
\[
R = 1,000,000 \times 0.00002
\]

\[
R = 20
\]

The simplified model estimates approximately 20 matching records.

The composite index:

(tenant_id, status, created_at)

matches the equality and range predicate structure.

Including customer_id and total_amount provides the remaining projected values.

This makes the index a covering candidate for the query.

Actual results depend on data distribution, correlation, table visibility, index size, and the optimizer's execution-cost calculations.
13. Index Cost and Performance Considerations
An index improves some access patterns while imposing additional storage and maintenance requirements.
Read performance
Potential improvements include:
- Reduced sequential row examination.
- Faster selective lookups.
- Efficient composite predicate matching.
- Reduced sorting when index ordering matches the query.
- Reduced heap access for suitable covering queries.
Write performance
Every relevant index must be maintained when rows are inserted, deleted, or updated.

An excessive number of indexes can increase:
- Transaction latency.
- WAL generation.
- Storage consumption.
- Cache pressure.
- Vacuum work.
- Maintenance overhead.
Index size
A composite index generally consumes more space than a single-column index.

Included columns increase the stored index payload.

Large included values can produce disproportionately large indexes.
Query frequency
A frequently executed query can justify an index even when the individual query improvement is relatively small.

A rarely executed query may not justify the storage and write overhead of a dedicated index.

Index design must therefore consider workload frequency and aggregate cost.
14. Edge Cases and Failure Conditions
Condition	Potential consequence	Handling
Missing statistics	Incorrect selectivity estimates	Validate metadata
Duplicate index keys	Invalid index definition	Reject duplicates
Missing leading key	No useful B-tree prefix	Mark index unusable
Range predicate	Limits subsequent search-key use	Stop prefix matching
Low-selectivity predicate	Sequential scan may be cheaper	Compare estimated costs
Correlated predicates	Independence assumption becomes inaccurate	Use real planner statistics
Excessive included columns	Larger indexes and write costs	Apply governance limits
Inactive index	Cannot serve as an eligible candidate	Exclude from recommendations
Invalid range fraction	Incorrect estimate	Reject invalid input
Stale database statistics	Poor execution plans	Run ANALYZE
High update frequency	Index maintenance overhead	Measure workload costs

15. Security and Operational Considerations
Index optimization is primarily a database-performance activity, but its implementation has operational security requirements.

Important controls include:
- Restrict index creation and removal privileges.
- Separate database administration from application read access.
- Use parameterized queries for application-generated SQL.
- Validate identifiers before constructing dynamic SQL.
- Monitor storage growth.
- Review production index changes.
- Avoid unnecessary exposure of query literals and sensitive parameters in telemetry.
- Monitor index usage and write overhead.
- Maintain backups before major schema changes.
PostgreSQL identifiers cannot be supplied as ordinary query parameters. Dynamic identifiers must be validated and safely quoted.

The SQL implementation uses PostgreSQL's format() with %I for a dynamic table identifier.

For large production tables, CREATE INDEX CONCURRENTLY may reduce write blocking during index creation. It cannot run inside a transaction block and requires separate operational handling.
16. Limitations of the Implementations
The Python, JavaScript, C++17, and Java 17 programs use simplified statistical and comparative cost models.

They do not implement a complete database optimizer.

Their selectivity estimates assume independent predicates and simplified distributions.

They do not model every PostgreSQL execution mechanism, including:
- Multi-column extended statistics.
- Most-common-value combinations.
- Histogram boundary interpolation.
- Bitmap index scans.
- Parallel sequential scans.
- Buffer-cache state.
- Visibility-map behavior.
- Dead tuples.
- Index correlation.
- Work-memory limits.
- Partition pruning.
- Actual I/O latency.
The SQL recommendation engine is also an educational model. It does not create hypothetical indexes or guarantee that a proposed index will be selected by PostgreSQL.

The actual PostgreSQL planner remains responsible for execution-plan selection.
17. Complexity Considerations
Let:
- \(C\) represent the number of indexed columns.
- \(I\) represent the number of candidate indexes.
- \(P\) represent the number of query predicates.
- \(W\) represent the number of workload queries.
- \(K\) represent the number of keys in an index.
Operation	Approximate complexity
Equality selectivity lookup	\(O(1)\) with indexed metadata
Range selectivity lookup	\(O(1)\) with stored metadata
Composite-prefix matching	\(O(K)\)
Projection coverage	\(O(K + C)\) using sets
Candidate evaluation	\(O(I(K + P + C))\)
Workload analysis	\(O(WI(K + P + C))\)

These estimates describe the educational implementations rather than the complexity of PostgreSQL's internal optimizer.
18. Practical Evaluation Criteria
An index should be evaluated using actual workload measurements.

The following indicators are useful:
Metric	Purpose
Execution time	Measures query duration
Rows returned	Shows result cardinality
Rows examined	Indicates filtering efficiency
Shared buffer hits	Measures cached-page access
Shared buffer reads	Measures physical or lower-level page reads
Heap fetches	Helps assess index-only scan effectiveness
Index size	Measures storage overhead
Index scans	Indicates observed index usage
Write latency	Measures maintenance impact
Query frequency	Establishes workload importance

A sound optimization decision considers these measurements together rather than relying on selectivity alone.
