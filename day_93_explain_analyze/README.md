# EXPLAIN ANALYZE: Measuring Actual Query Execution

## 1. Technical Overview

PostgreSQL query optimization involves understanding how the database transforms an SQL statement into an executable plan and how that plan performs against actual data.

`EXPLAIN ANALYZE` provides measurements from the execution of a SQL statement. It allows developers and database administrators to compare the query planner's estimates with observed execution behavior.

The principal distinction is between predicted execution characteristics and measured execution characteristics.

| Command | Purpose | Executes SQL |
|---|---|---|
| `EXPLAIN` | Displays the estimated execution plan | No |
| `EXPLAIN ANALYZE` | Displays the plan and actual execution measurements | Yes |
| `EXPLAIN (BUFFERS)` | Reports buffer activity when combined with execution analysis | Depends on ANALYZE |
| `EXPLAIN (FORMAT JSON)` | Produces machine-readable plan information | Depends on ANALYZE |
| `EXPLAIN (SETTINGS)` | Reports relevant non-default planner settings | Depends on ANALYZE |

The five implementations approach execution-plan analysis through different engineering perspectives:

- Python implements recursive plan interpretation and diagnostic reporting.
- JavaScript implements an event-driven monitoring and policy-evaluation system.
- C++17 implements a structured query-governance engine.
- Java 17 implements an enterprise-oriented analysis service.
- PostgreSQL provides an executable database performance laboratory.

## 2. Understanding PostgreSQL Query Execution

### 2.1 Query Planning

When PostgreSQL receives a query, it evaluates alternative execution strategies and selects a plan according to estimated costs.

The planner considers:

- Available indexes.
- Table statistics.
- Estimated row counts.
- Predicate selectivity.
- Join conditions.
- Sorting requirements.
- Aggregation requirements.
- Memory-related execution considerations.
- Available parallel execution strategies.

The resulting plan represents the database's selected approach to executing the statement.

### 2.2 Estimated Cost

PostgreSQL execution plans commonly contain:

- `Startup Cost`: Estimated cost before the first output row becomes available.
- `Total Cost`: Estimated cost of completing the operation.
- `Plan Rows`: Estimated number of rows produced.
- `Plan Width`: Estimated average output-row width.

Cost values are planner units, not milliseconds.

A query with a higher estimated cost is not necessarily slower in actual wall-clock time than another query.

Cost estimates should be interpreted in the context of the same database configuration and workload.

### 2.3 Actual Execution Measurements

With `ANALYZE TRUE`, PostgreSQL executes the statement and records runtime observations.

Important fields include:

| Field | Meaning |
|---|---|
| `Actual Startup Time` | Observed time until the first row is produced |
| `Actual Total Time` | Observed time until the node completes |
| `Actual Rows` | Average rows produced per loop |
| `Actual Loops` | Number of node executions |
| `Planning Time` | Time spent generating the plan |
| `Execution Time` | Total measured execution time |

A distinction is necessary when interpreting loops.

For a node reporting:

- Actual Rows: 100
- Actual Loops: 5

The node produces approximately 500 rows across its executions.

The reported row count is generally per loop, not the cumulative number of rows across all loops.

Similarly, node timing is generally reported per loop. Multiplying by loops provides an approximate cumulative node time, but node timings must not be summed to calculate total query execution time because parent and child operations overlap in the execution tree.

## 3. Execution Plan Structure

PostgreSQL represents an execution plan as a tree.

Each node performs a specific operation and may consume rows from child nodes.

Example:

    Hash Join
    |
    +-- Seq Scan: customers
    |
    +-- Index Scan: orders

The parent join combines the outputs of its child operations.

Execution nodes can be classified into several groups.

### 3.1 Scan Operations

| Operation | Function |
|---|---|
| Seq Scan | Reads table rows sequentially |
| Index Scan | Uses an index to locate matching table rows |
| Index Only Scan | Retrieves eligible data from the index without requiring ordinary heap access for every row |
| Bitmap Index Scan | Builds a bitmap of matching tuple locations |
| Bitmap Heap Scan | Uses bitmap locations to retrieve heap tuples |

A sequential scan is not inherently inefficient. It can be the appropriate choice when a query must retrieve a large proportion of a table.

An index scan is not automatically faster. Random heap access, poor selectivity, and index maintenance costs can make an index-based strategy less efficient.

### 3.2 Join Operations

| Join | Mechanism |
|---|---|
| Nested Loop | Iterates through one input and searches the other input |
| Hash Join | Builds a hash structure from one input and probes it using the other |
| Merge Join | Combines inputs ordered on their join keys |

Nested loops are often effective when one input is small and the other has a suitable index.

Hash joins are frequently useful for larger equality joins.

Merge joins can be efficient when inputs are already ordered or can be sorted economically.

The planner chooses among available strategies using estimated costs.

### 3.3 Sorting and Aggregation

Important execution nodes include:

- `Sort`
- `Incremental Sort`
- `Aggregate`
- `GroupAggregate`
- `HashAggregate`
- `Gather`
- `Gather Merge`

A sort operation can consume significant memory.

When an operation cannot complete within available memory, PostgreSQL may use temporary files.

Temporary block reads and writes in an execution plan can indicate disk-based processing.

## 4. Cardinality Estimation

Cardinality refers to the number of rows produced or processed by an operation.

The planner estimates cardinality before execution. Actual measurements reveal whether those estimates were accurate.

Consider:

| Metric | Value |
|---|---:|
| Estimated rows | 100 |
| Actual rows | 900 |
| Actual-to-estimated ratio | 9 |

The planner underestimated the observed number of rows by a factor of nine.

This discrepancy can affect:

- Join selection.
- Join ordering.
- Index selection.
- Memory allocation.
- Sorting decisions.
- Aggregation strategies.

### 4.1 Common Causes

Cardinality estimation problems can result from:

1. Outdated table statistics.
2. Highly skewed values.
3. Correlated columns.
4. Complex predicates.
5. Inaccurate assumptions about data distribution.
6. Parameter-sensitive execution behavior.

### 4.2 ANALYZE

PostgreSQL `ANALYZE` collects statistical information about table contents.

The planner uses these statistics to estimate query selectivity and cardinality.

Example:

`ANALYZE orders;`

For columns with unusual distributions, the statistics target can be increased.

Example:

`ALTER TABLE orders ALTER COLUMN order_status SET STATISTICS 500;`

Extended statistics can also capture dependencies and common combinations of column values.

Example:

`CREATE STATISTICS stats_customer_city_status (dependencies, mcv) ON city, customer_status FROM customers;`

Improved statistics can improve planner estimates, but they do not guarantee a faster execution plan.

## 5. Buffer Analysis

Execution time alone does not explain the resources consumed by a query.

Buffer statistics provide information about data access.

Important fields include:

| Field | Interpretation |
|---|---|
| Shared Hit Blocks | Shared-buffer blocks found in memory |
| Shared Read Blocks | Blocks read into shared buffers |
| Shared Dirtied Blocks | Blocks modified in shared buffers |
| Shared Written Blocks | Blocks written from shared buffers |
| Local Hit Blocks | Local-buffer blocks found in memory |
| Temp Read Blocks | Temporary blocks read |
| Temp Written Blocks | Temporary blocks written |

A buffer hit does not mean the query performed no work. PostgreSQL still processes the retrieved data.

A shared-buffer read also does not necessarily represent a physical storage-device read because the operating system may satisfy the underlying request through its filesystem cache.

Buffer statistics must therefore be interpreted alongside operating-system and database measurements.

## 6. Python Implementation

### 6.1 Architecture

The Python implementation uses structured data classes to represent execution nodes and query measurements.

Its principal components are:

| Component | Responsibility |
|---|---|
| `PlanMetrics` | Stores execution-node measurements |
| `QueryAnalysis` | Represents a complete query execution |
| `PlanAnalyzer` | Inspects nodes and identifies performance issues |
| `Benchmark` | Calculates timing statistics |
| `load_plan()` | Reads PostgreSQL JSON execution plans |

### 6.2 Recursive Plan Analysis

PostgreSQL JSON plans contain nested `Plans` arrays.

The Python implementation recursively processes these structures.

Each node is examined for:

- Estimated row count.
- Actual row count.
- Loop count.
- Execution time.
- Buffer activity.
- Sequential scans.
- Temporary I/O.

The analyzer identifies significant cardinality differences and configured performance warnings.

### 6.3 External Plan Integration

The Python program supports reading JSON output generated by PostgreSQL.

The input file must contain the array returned by `EXPLAIN (ANALYZE, FORMAT JSON)`.

The program validates the document before extracting its measurements.

This approach separates database execution from application-level plan analysis.

### 6.4 Benchmark Statistics

The benchmark implementation calculates:

- Minimum execution time.
- Maximum execution time.
- Arithmetic mean.
- Median.
- P95.
- Standard deviation.

Repeated measurements are more useful than relying on one execution.

The sample implementation uses the standard library and does not require an external database driver.

## 7. JavaScript Implementation

### 7.1 Event-Driven Architecture

The JavaScript implementation models query-plan monitoring as an event-driven system.

Its principal components are:

| Component | Responsibility |
|---|---|
| `QueryExecutionPlan` | Validates PostgreSQL plan documents |
| `PlanMetrics` | Extracts node-level measurements |
| `PerformancePolicy` | Evaluates performance conditions |
| `ExecutionMonitor` | Coordinates analysis and monitoring events |
| `Benchmark` | Compares repeated execution measurements |

### 7.2 Monitoring Events

The monitor emits two important events:

- `analyzed`
- `performance-warning`

The first indicates that an execution plan has been analyzed.

The second indicates that one or more configured performance conditions have been detected.

This architecture allows other application components to subscribe to monitoring events without coupling themselves to the plan-analysis implementation.

### 7.3 State Management

The monitoring service maintains bounded execution history using a `Map`.

Each query identifier can retain up to 100 analysis records.

This limits memory consumption when a monitoring process operates continuously.

The implementation also uses:

- `EventEmitter` for event communication.
- Promises and asynchronous file operations for external plan loading.
- Structured objects for diagnostics.
- Validation errors for malformed plan documents.

## 8. C++17 Implementation

### 8.1 Query Governance Engine

The C++ implementation uses explicit domain types and value-oriented structures.

The main components are:

| Component | Responsibility |
|---|---|
| `PlanNode` | Represents an execution-plan node |
| `QueryExecution` | Represents query-level measurements |
| `BufferMetrics` | Stores buffer statistics |
| `Policy` | Defines performance thresholds |
| `GovernanceEngine` | Evaluates execution plans |
| `BenchmarkEngine` | Calculates and compares timing statistics |

### 8.2 Domain Modeling

Execution nodes are represented by an enumeration.

This prevents arbitrary strings from becoming the internal representation of execution operations.

Each node contains its own measurements and child nodes.

The implementation validates the execution tree recursively before evaluating performance policies.

### 8.3 Governance Conditions

The engine checks:

- Slow query execution.
- Cardinality estimation discrepancies.
- Large sequential scans.
- Temporary writes.
- Shared-buffer reads.

Findings are classified by severity.

The design separates measured data from the policies used to interpret that data.

This allows performance thresholds to change without modifying the execution-plan representation.

### 8.4 Complexity

Let:

- N represent the number of execution-plan nodes.
- S represent the number of benchmark samples.

Plan traversal requires O(N) time.

The recursive implementation uses O(N) additional storage for the execution tree representation and O(H) traversal stack space, where H is tree depth.

Benchmark sorting requires O(S log S) time.

The standard-library implementation avoids third-party dependencies.

## 9. Java 17 Implementation

### 9.1 Enterprise Architecture

The Java implementation separates domain representation, analysis services, policy evaluation, and query history.

It uses Java records for immutable data structures.

The major components are:

| Component | Responsibility |
|---|---|
| `PlanNode` | Immutable execution-node representation |
| `QueryExecution` | Query-level measurement record |
| `PerformancePolicy` | Configurable analysis rules |
| `ExecutionPlanInspector` | Plan evaluation service |
| `AnalysisService` | Coordinates the analysis workflow |
| `QueryRegistry` | Maintains query analysis states |
| `BenchmarkService` | Calculates benchmark statistics |

### 9.2 Immutable Domain Objects

Records represent query execution information and performance findings.

Collections containing execution-plan children and analysis findings are copied into immutable lists.

This reduces accidental modification after validation.

### 9.3 Service-Based Analysis

The `PlanInspector` interface separates plan inspection from the service responsible for coordinating execution analysis.

The analysis service:

1. Registers a query.
2. Validates its execution measurements.
3. Evaluates the execution tree.
4. Produces performance findings.
5. Updates the query registry.
6. Returns an immutable analysis report.

### 9.4 Query State Transitions

The example models the following states:

    REGISTERED
        |
        v
    ANALYZED
        |
        or
        v
    WARNING / FAILED

The states represent the application's analysis workflow, not PostgreSQL server transaction states.

The query registry rejects duplicate registrations and invalid state transitions.

## 10. PostgreSQL Implementation

### 10.1 Database Structure

The SQL implementation creates a dedicated schema named `explain_lab`.

Its principal relational entities are:

| Table | Purpose |
|---|---|
| `customers` | Customer records |
| `products` | Product information |
| `orders` | Customer orders |
| `order_items` | Individual order products |
| `query_measurements` | Recorded query performance measurements |

Foreign keys preserve relationships between customers, orders, products, and order items.

Check constraints enforce valid monetary values, quantities, and status values.

Unique constraints protect customer email addresses.

### 10.2 Indexes

The SQL laboratory creates indexes for common retrieval and join conditions.

Examples include:

- Customer-based order retrieval.
- Order-status filtering.
- Date-based ordering.
- Order-item lookup.
- Product-based retrieval.
- Covering indexes for selected customer-order queries.

An index introduces storage and write-maintenance costs.

It should be evaluated against actual workload characteristics rather than added automatically for every query condition.

### 10.3 Actual Execution Experiments

The SQL file contains multiple execution experiments.

These include:

- Simple indexed retrieval.
- Join execution.
- Grouped aggregation.
- Sorting.
- Cardinality estimation.
- JSON plan output.
- Controlled access-method comparisons.
- Transaction-safe DML plan inspection.

The examples allow examination of how PostgreSQL chooses and executes different operations.

### 10.4 Measurement Repository

The `query_measurements` table stores repeated performance observations.

Its records contain:

- Query name.
- Plan version.
- Planning time.
- Execution time.
- Execution environment.
- Measurement timestamp.
- Notes.

The `query_performance_summary` view calculates average, minimum, maximum, median, and P95 execution times.

A comparison query evaluates baseline and optimized median measurements.

This is useful for maintaining performance records across application releases.

## 11. Interpreting Performance Results

### 11.1 Execution Time

Execution time measures the time required to execute the statement after planning.

It should not be interpreted independently of the environment.

Important influences include:

- Concurrent workloads.
- Cache state.
- Storage latency.
- CPU availability.
- Memory pressure.
- Data volume.
- Parallel execution.
- Network latency outside the measured database execution.

PostgreSQL execution time is not a complete measurement of end-to-end application response time.

### 11.2 Planning Time

Planning time measures the time spent selecting an execution plan.

For complex queries with many joins, planning can become significant.

Reducing execution time while substantially increasing planning time may not improve every workload, particularly when queries are executed frequently with short execution durations.

### 11.3 Actual Rows Versus Estimated Rows

Large differences between estimated and observed rows should be investigated.

The important question is not whether every estimate is exact.

It is whether estimation errors lead to unsuitable execution decisions.

### 11.4 Index Selection

An index should be evaluated according to:

- Predicate selectivity.
- Number of matching rows.
- Table size.
- Heap access requirements.
- Index size.
- Cache behavior.
- Write overhead.

A sequential scan may outperform an index scan when retrieving a large proportion of a table.

### 11.5 Join Performance

Join performance depends on the size and distribution of the input relations, join selectivity, available indexes, and planner estimates.

A nested loop that performs well with a small outer relation may perform poorly when the outer relation becomes substantially larger.

A hash join may be preferable for a larger equality join, provided its memory requirements are manageable.

## 12. Benchmarking and Performance Comparison

A reliable optimization experiment should use a consistent procedure.

    Establish baseline query
              |
              v
    Execute repeated measurements
              |
              v
    Record execution plans
              |
              v
    Identify expensive operations
              |
              v
    Modify query or database design
              |
              v
    Collect new measurements
              |
              v
    Compare median and P95
              |
              v
    Validate correctness

For example:

| Measurement | Baseline | Optimized |
|---|---:|---:|
| Sample 1 | 18.2 ms | 4.2 ms |
| Sample 2 | 17.8 ms | 4.0 ms |
| Sample 3 | 19.1 ms | 4.5 ms |
| Median | 18.2 ms | 4.2 ms |

Median improvement:

\[
\text{Improvement} =
\frac{\text{Baseline Median} -
\text{Optimized Median}}
{\text{Baseline Median}}
\times 100
\]

For the example:

\[
\text{Improvement} \approx 76.92\%
\]

This comparison describes the supplied measurements. It does not establish a universal performance improvement.

For rigorous experiments, measurements should use comparable data, database settings, workload conditions, and cache states.

## 13. Important Limitations and Operational Considerations

### 13.1 EXPLAIN ANALYZE Executes the Statement

This is an important operational distinction.

`EXPLAIN ANALYZE` executes the underlying SQL statement.

For a `SELECT`, it performs the actual retrieval and processing.

For an `INSERT`, `UPDATE`, or `DELETE`, it executes the corresponding modification.

A transaction followed by `ROLLBACK` can prevent ordinary transactional database changes from being committed, but it does not necessarily reverse external side effects or all nontransactional operations.

### 13.2 Measurement Overhead

Instrumentation introduces overhead.

`TIMING TRUE` measures node-level execution times, which can be useful for diagnosis but may affect very short operations.

For workloads where per-node timing is unnecessary, `TIMING FALSE` can reduce instrumentation overhead while retaining actual row and loop measurements.

### 13.3 Cache Effects

Repeated executions may benefit from cached data.

A faster second execution does not necessarily demonstrate a better execution plan.

Cache state should be considered when comparing results.

### 13.4 Production Safety

Production investigation should consider:

- Query execution duration.
- Locking behavior.
- Concurrent workload impact.
- Memory usage.
- Temporary file generation.
- Data-modification side effects.
- Sensitive query parameters.
- Permission requirements.

Execution plans can contain SQL text and object names. Their collection and storage should follow database access and information-security policies.

### 13.5 JSON Plan Compatibility

PostgreSQL JSON execution plans provide a structured interface for analysis.

Applications should still handle version-dependent plan properties, optional fields, parallel execution nodes, and nested structures.

The supplied Python and JavaScript implementations focus on representative plan properties rather than implementing a complete parser for every PostgreSQL execution-plan feature.

## 14. Technical Distinctions

| Concept | What It Measures or Enforces |
|---|---|
| EXPLAIN | Estimated execution strategy |
| EXPLAIN ANALYZE | Observed execution behavior |
| Planner cost | Estimated resource cost in planner units |
| Actual time | Measured execution time |
| Cardinality | Number of rows |
| Buffer hit | Block found in PostgreSQL shared buffers |
| Buffer read | Block read into shared buffers |
| Sequential scan | Sequential table access |
| Index scan | Index-based tuple retrieval |
| ANALYZE | Collection of database statistics |
| Benchmarking | Comparison of repeated measurements |
| Query optimization | Improvement of query execution behavior |

The central distinction is that `EXPLAIN` describes what PostgreSQL expects to execute, while `EXPLAIN ANALYZE` reveals what happened during an actual execution.
