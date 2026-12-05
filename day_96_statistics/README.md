# Database Statistics: Histograms, Cardinality Estimation and Query Planner Statistics

## 1. Introduction

Database statistics describe the distribution of data stored in relational tables. PostgreSQL uses these statistics to estimate the number of rows produced by query operations and select an execution plan.

A query optimizer evaluates alternative execution strategies using estimated cardinalities and costs. Inaccurate statistics can produce inaccurate cardinality estimates, which can lead to inefficient access paths, join orders and join algorithms.

This implementation studies three connected areas:

- Histograms represent value distributions.
- Cardinality estimation predicts the number of rows satisfying query conditions.
- Planner statistics provide information used by cost-based query optimization.

The five implementations use independent computational models and database mechanisms.

## 2. Statistical Foundations

### 2.1 Frequency distribution

A frequency distribution records the number of occurrences of individual values.

For a column containing the values:

| Value | Frequency |
|---|---:|
| 1 | 500 |
| 2 | 200 |
| 3 | 100 |
| 4 | 80 |
| 5 | 60 |
| Other values | 60 |

The total frequency is 1,000.

The frequency of a value is different from its selectivity. Frequency is a row count, whereas selectivity is the proportion of table rows satisfying a predicate.

\[
Selectivity(P)=\frac{Rows(P)}{TotalRows}
\]

For example, if 500 out of 1,000 rows contain the value 1:

\[
Selectivity(customer\_segment=1)=0.5
\]

### 2.2 Distinct-value count

The number of distinct values in a column is called its number of distinct values, or NDV.

For a column:

`[1, 1, 1, 2, 2, 3, 4, 4]`

The row count is 8, while NDV is 4.

A basic equality estimate assumes that values are distributed uniformly:

\[
EstimatedRows=\frac{N}{NDV}
\]

For 8 rows and 4 distinct values:

\[
EstimatedRows=\frac{8}{4}=2
\]

This assumption is unreliable when some values occur much more frequently than others.

### 2.3 Null fraction

The null fraction represents the proportion of rows containing NULL.

\[
NullFraction=\frac{NullRows}{TotalRows}
\]

NULL is not an ordinary data value. Equality comparisons with NULL require SQL's three-valued logic and should be expressed using `IS NULL` or `IS NOT NULL`.

### 2.4 Minimum and maximum

Minimum and maximum values establish the observed boundaries of a column distribution.

They help determine whether a predicate can match any values.

For example, a predicate requesting an income greater than the observed maximum has an estimated result of zero when the statistics accurately represent the current data.

## 3. Histograms

A histogram divides a distribution into intervals called buckets.

Each bucket stores information about its value boundaries and the number of observations it represents.

### 3.1 Equi-width histograms

An equi-width histogram divides the numeric value range into intervals with equal widths.

For minimum value \(m\), maximum value \(M\), and \(k\) buckets:

\[
Width=\frac{M-m}{k}
\]

The interval boundaries are calculated from the minimum and the bucket width.

Characteristics:

- Bucket widths are equal.
- Bucket frequencies can differ considerably.
- They are straightforward to construct.
- They can represent skewed distributions inefficiently.

### 3.2 Equi-depth histograms

An equi-depth histogram attempts to place approximately the same number of observations in each bucket.

For \(N\) observations and \(k\) buckets:

\[
TargetFrequency\approx\frac{N}{k}
\]

Characteristics:

- Bucket frequencies are approximately equal.
- Bucket widths can differ.
- Dense regions receive narrower intervals.
- Sparse regions receive wider intervals.

The Python, JavaScript, C++17 and Java 17 implementations construct equi-depth histograms and provide an equi-width alternative in Python, C++17 and Java.

### 3.3 Histogram interpolation

A range predicate can intersect only part of a histogram bucket.

The implementations use a simplified uniform interpolation assumption within an intersected bucket.

For a bucket with boundaries \(L\) and \(U\), and a requested interval \([a,b]\):

\[
Fraction=\frac{\min(U,b)-\max(L,a)}{U-L}
\]

The estimated bucket contribution is:

\[
EstimatedRows=BucketFrequency\times Fraction
\]

This approximation is useful for demonstrating range estimation, but it is not a complete implementation of PostgreSQL's histogram semantics.

Real database estimators account for additional information, including most-common values, boundary conventions, null fractions and data-specific assumptions.

## 4. Most-Common Values

A Most-Common-Values list, or MCV list, stores frequent values and their observed or estimated frequencies.

This improves equality estimates for skewed columns.

For example:

| Value | Frequency |
|---|---:|
| 1 | 500 |
| 2 | 200 |
| 3 | 100 |

A uniform estimator might predict that every value occurs approximately the same number of times.

An MCV-aware estimator uses the stored frequency for known common values.

For values outside the MCV list, a simplified estimator distributes the remaining rows across the remaining distinct values:

\[
EstimatedFrequency=
\frac{RemainingRows}{RemainingNDV}
\]

The MCV and histogram mechanisms provide complementary information.

## 5. Cardinality Estimation

Cardinality refers to the number of rows in a relation or the number of rows produced by an operation.

The query optimizer needs estimates for:

- Table scans.
- Selection predicates.
- Range predicates.
- Join operations.
- Aggregations.
- Intermediate query results.

### 5.1 Equality estimation

For an equality predicate, the estimator can use an MCV frequency when the requested value appears in the MCV list.

For other values, it uses the remaining distinct-value estimate.

### 5.2 Range estimation

Range estimation examines histogram buckets and estimates the fraction of each bucket satisfying the predicate.

This is particularly important for predicates involving:

- Greater-than comparisons.
- Less-than comparisons.
- BETWEEN conditions.
- Date and numeric ranges.

### 5.3 Join cardinality

A simplified equality-join estimate is:

\[
JoinRows\approx
\frac{N_L\times N_R}
{\max(NDV_L,NDV_R)}
\]

Where:

- \(N_L\) represents the left relation's row count.
- \(N_R\) represents the right relation's row count.
- \(NDV_L\) represents the left join column's distinct count.
- \(NDV_R\) represents the right join column's distinct count.

This model assumes a simplified distribution and compatible join domains.

It does not fully account for foreign-key constraints, overlapping value domains, skew, NULL values or correlations.

## 6. Estimation Accuracy

An estimator should be evaluated against actual query results.

The implementations use Q-error to measure multiplicative estimation error.

\[
QError=
\max\left(
\frac{EstimatedRows}{ActualRows},
\frac{ActualRows}{EstimatedRows}
\right)
\]

When both estimates are zero, Q-error is defined as 1.

A Q-error of 1 represents an exact estimate.

A Q-error of 10 means the larger value is ten times the smaller value.

Q-error is useful because it treats overestimation and underestimation symmetrically on a multiplicative scale.

The PostgreSQL implementation stores example observations and calculates Q-error through a database view.

## 7. Query Planner Statistics

PostgreSQL collects and maintains statistics to support query planning.

The principal mechanisms include:

| Mechanism | Purpose |
|---|---|
| `ANALYZE` | Collects column statistics |
| `VACUUM` | Reclaims or makes dead tuple space reusable |
| `pg_stats` | Exposes column statistics |
| `pg_class` | Stores relation metadata and estimated row information |
| `pg_stat_user_tables` | Exposes table activity and maintenance counters |
| `CREATE STATISTICS` | Defines extended statistics |
| `EXPLAIN` | Displays the planned execution strategy |
| `EXPLAIN ANALYZE` | Executes a statement and reports actual execution information |

### 7.1 ANALYZE

`ANALYZE` samples table data and updates planner statistics.

The optimizer uses these statistics to estimate predicate selectivity and operation cardinality.

Statistics can become less representative when data changes substantially.

PostgreSQL supports automatic statistics maintenance through autovacuum and autoanalyze.

### 7.2 Statistics targets

The statistics target controls the level of detail collected for an individual column.

A higher target can allow more histogram boundaries and MCV entries.

For example:

`ALTER TABLE customers ALTER COLUMN customer_segment SET STATISTICS 500;`

A larger target can improve estimates for complex or skewed distributions, but statistics collection and storage can require more resources.

The best target depends on the data distribution and workload.

### 7.3 Extended statistics

Individual column statistics cannot fully represent relationships between different columns.

Consider two columns:

- `region`
- `account_status`

If certain account statuses occur more frequently in particular regions, treating the columns as statistically independent can produce inaccurate estimates for combined predicates.

PostgreSQL supports extended statistics.

The implementation creates statistics using:

- `dependencies`: functional or near-functional dependencies.
- `mcv`: multicolumn most-common-value combinations.
- `ndistinct`: distinct combinations of multiple columns.

Example:

`CREATE STATISTICS customer_region_status_stats (dependencies, mcv, ndistinct) ON region, account_status, customer_segment FROM customers;`

Extended statistics help the planner account for selected relationships between columns belonging to the same table.

They do not provide a complete model of arbitrary cross-table correlations.

## 8. Cost-Based Query Planning

A query planner evaluates alternative execution strategies and estimates their costs.

Possible access paths include:

- Sequential scans.
- Index scans.
- Index-only scans.
- Bitmap scans.

Possible join strategies include:

- Nested-loop joins.
- Hash joins.
- Merge joins.

The planner selects a plan based on estimated costs rather than simply choosing the operation with the fewest rows.

### 8.1 Sequential scans

A sequential scan examines table pages and evaluates qualifying rows.

It can be efficient when a query requires a substantial proportion of a table.

### 8.2 Index scans

An index scan uses an index to locate qualifying tuples.

It can be efficient for selective predicates, although random page access and heap access can increase costs.

An available index does not guarantee that PostgreSQL will use it.

### 8.3 Cost parameters

Important PostgreSQL cost parameters include:

| Parameter | Meaning |
|---|---|
| `seq_page_cost` | Cost assigned to sequential page access |
| `random_page_cost` | Cost assigned to random page access |
| `cpu_tuple_cost` | Cost of processing a tuple |
| `cpu_operator_cost` | Cost of evaluating an operator |
| `cpu_index_tuple_cost` | Cost of processing an index tuple |

These values are relative planning costs, not direct measurements of milliseconds.

The C++ and Python implementations use deliberately simplified cost formulas to demonstrate access-path decisions. They are educational models rather than replicas of PostgreSQL's planner.

## 9. Implementation Architecture

### 9.1 Python: Statistical simulation

The Python implementation uses:

- Dataclasses for histogram buckets and column statistics.
- Enums for histogram strategies and access paths.
- Lists and dictionaries for statistical distributions.
- `Counter` for frequency aggregation.
- Separate collector, estimator, catalog and planner classes.

The `StatisticsCollector` constructs histograms and MCV lists.

The `CardinalityEstimator` evaluates equality, range and join estimates.

The `QueryPlanner` compares illustrative sequential and index scan costs.

The `StatisticsCatalog` tracks table modifications and statistics freshness.

Assertions validate empty tables, all-null columns and estimation boundaries.

### 9.2 JavaScript: Event-driven statistics management

The JavaScript implementation emphasizes asynchronous processing and event-driven state management.

Its main components are:

| Component | Responsibility |
|---|---|
| `ColumnProfile` | Builds histograms and MCV statistics |
| `RelationStatistics` | Organizes relation-level metadata |
| `CardinalityModel` | Estimates joins and measures Q-error |
| `QueryPlanner` | Compares alternative access paths |
| `StatisticsRepository` | Tracks modifications and asynchronous analysis |

`EventEmitter` communicates table registration, modification and analysis events.

The asynchronous `analyze()` operation checks the table version before committing its result.

If the table changes while statistics are being collected, the operation rejects the result instead of marking outdated statistics as current.

### 9.3 C++17: Cardinality estimation engine

The C++17 implementation uses:

- Structs for histogram buckets and plans.
- Enums for histogram strategies and access paths.
- STL containers for distributions and metadata.
- Classes for histogram construction, estimation and planning.
- Exceptions for invalid statistical inputs.

`HistogramBuilder` separates histogram construction from estimation.

`CardinalityEstimator` provides equality, range and join calculations.

`GovernanceEngine` compares the estimated cost of alternative access paths.

`StatisticsLifecycle` tracks modifications and determines when statistics require refreshing.

The design separates statistical calculations from planning decisions.

### 9.4 Java 17: Enterprise statistics services

The Java implementation uses explicit domain types and service boundaries.

Important components include:

- Immutable `Bucket` and `QueryPlan` records.
- `ColumnStatistics` for validated column metadata.
- `StatisticsCollector` for statistical collection.
- `Relation` for relation-level state.
- `CardinalityService` for cardinality calculations.
- `QueryPlanningService` for access-path selection.
- `StatisticsRegistry` for statistics lifecycle management.

The registry uses synchronization and version checks to prevent concurrent statistics collection from overwriting newer table state.

`CompletableFuture` provides asynchronous analysis.

Immutable records and copied collections prevent external callers from modifying stored statistical metadata.

### 9.5 PostgreSQL: Relational statistics laboratory

The SQL implementation creates two related tables:

- `customers`
- `orders`

The generated records deliberately introduce skewed customer segments, null values, repeated income values and nonuniform order amounts.

The database script demonstrates:

- Primary and foreign keys.
- Check constraints.
- Index creation.
- Data generation.
- `ANALYZE`.
- Statistics inspection through `pg_stats`.
- Histograms and MCV values.
- Extended statistics.
- Join cardinality.
- Query plan inspection.
- Q-error reporting.
- Statistics maintenance.
- Database validation.

The `inspect_column_statistics` function provides a reusable interface for retrieving selected column statistics.

## 10. Statistics Lifecycle

A database statistics lifecycle can be represented as:

`Data modification → Statistics become less representative → ANALYZE → Updated statistics → Query planning`

The four implementations model this process using table versions and modification counters.

A statistics version identifies the data state associated with a collection operation.

A modification counter helps determine whether refreshing statistics is necessary.

The JavaScript and Java implementations also demonstrate how asynchronous collection must account for concurrent modifications.

PostgreSQL uses its own internal mechanisms, including automatic maintenance thresholds and sampling procedures.

The educational version does not reproduce PostgreSQL's exact autovacuum decision rules.

## 11. Important Edge Cases

| Condition | Statistical implication |
|---|---|
| Empty table | No rows can satisfy a predicate |
| All-null column | No non-null histogram distribution exists |
| Single distinct value | A histogram may contain one bucket |
| Highly skewed data | Uniform equality estimates become unreliable |
| Large number of distinct values | Sampling can affect estimated frequencies |
| Correlated columns | Independent selectivity assumptions can fail |
| Concurrent modifications | Collected statistics may become outdated |
| Rare values | MCV lists may not represent individual frequencies |
| Incorrect histogram boundaries | Range estimates can become inaccurate |
| Stale statistics | The optimizer can select an inefficient plan |

## 12. Performance and Complexity

Let:

- \(N\) represent the number of observed values.
- \(K\) represent the number of histogram buckets.
- \(D\) represent the number of distinct values.
- \(M\) represent the number of stored MCV values.

The principal educational implementations have the following approximate costs:

| Operation | Complexity |
|---|---|
| Sorting values | \(O(N\log N)\) |
| Frequency aggregation with hashing | Expected \(O(N)\) |
| Frequency aggregation with ordered maps | \(O(N\log D)\) |
| Equi-depth construction after sorting | \(O(K)\) |
| Equi-width construction after sorting | \(O(N+K)\) |
| Equality lookup in an ordered MCV map | \(O(\log M)\) |
| Histogram range estimation | \(O(K)\) |
| Join estimation | \(O(1)\) |
| Access-path comparison | \(O(1)\) |

These complexities describe the educational implementations, not PostgreSQL's complete internal execution algorithms.

Production database systems must also consider sampling, disk I/O, memory consumption, concurrent transactions, index correlation, partitioning and workload characteristics.

## 13. Accuracy and Limitations

The implementations intentionally use simplified statistical models.

They do not reproduce all PostgreSQL internal algorithms.

Important differences include:

1. PostgreSQL uses sampled data rather than requiring a complete in-memory copy of every column.
2. PostgreSQL has specific histogram boundary semantics.
3. MCV frequencies and histogram information are interpreted together.
4. PostgreSQL maintains relation-level and column-level estimates.
5. Extended statistics provide additional information about selected correlations.
6. Join estimation involves more complex assumptions and algorithms.
7. PostgreSQL's cost model accounts for multiple execution resources and access methods.
8. Actual execution performance also depends on caching, concurrency, I/O and memory availability.

An estimated cardinality is not the same as an actual row count. `EXPLAIN ANALYZE` provides execution measurements that can be compared with estimates.

## 14. Practical Interpretation

When examining an inefficient query, the following sequence provides a useful diagnostic method:

1. Identify the expensive operation in the execution plan.
2. Compare estimated rows with actual rows.
3. Calculate Q-error for significant estimation differences.
4. Inspect the affected columns in `pg_stats`.
5. Check null fractions, MCV lists and histogram boundaries.
6. Determine whether the data is skewed or correlated.
7. Inspect whether statistics are current.
8. Evaluate whether extended statistics are appropriate.
9. Collect updated statistics where justified.
10. Compare execution plans and actual execution measurements.

The central relationship is:

`Data distribution → Statistical representation → Cardinality estimation → Cost estimation → Execution plan`

Accurate statistics improve the information available to the optimizer. They do not guarantee that every selected execution plan will be optimal, but they are a fundamental requirement for reliable cost-based query planning.
