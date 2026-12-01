# Reading Query Execution Plans

## 1. Technical Scope

A query execution plan describes how a database executes an SQL statement. It identifies the operations selected by the query optimizer, their relationships, estimated resource requirements, and, when execution statistics are collected, their observed behavior.

Reading execution plans is a practical database performance-engineering skill. It helps identify inefficient access paths, inaccurate cardinality estimates, expensive joins, unnecessary sorting, physical I/O, and resource-intensive intermediate operations.

This project implements five complementary components:

| Component | Engineering perspective | Main responsibility |
|---|---|---|
| Python | Analytical | Parse, inspect and report execution plans |
| JavaScript | Event-driven | Evaluate diagnostic rules and manage snapshots |
| C++17 | Performance-oriented | Implement a typed execution-plan diagnostic engine |
| Java 17 | Enterprise-oriented | Model immutable plan data and manage analysis policies |
| PostgreSQL | Relational | Store, normalize, analyze and compare execution-plan snapshots |

All implementations use PostgreSQL execution-plan concepts.

## 2. Understanding PostgreSQL Execution Plans

### 2.1 EXPLAIN

`EXPLAIN` displays the execution strategy selected by PostgreSQL without executing the query.

Example:

`EXPLAIN SELECT * FROM orders WHERE customer_id = 100;`

A typical output contains a tree of execution nodes.

Each node represents an operation such as:

- Sequential Scan
- Index Scan
- Index Only Scan
- Bitmap Heap Scan
- Nested Loop
- Hash Join
- Merge Join
- Sort
- Aggregate
- Hash

The hierarchy represents the relationships between operations. Child nodes provide input to their parent nodes.

### 2.2 EXPLAIN ANALYZE

`EXPLAIN ANALYZE` executes the statement and reports observed execution statistics.

Example:

`EXPLAIN ANALYZE SELECT * FROM orders WHERE customer_id = 100;`

It provides information such as:

- Actual startup time
- Actual total time
- Actual rows
- Number of loops
- Planning time
- Execution time

For a statement that modifies data, `EXPLAIN ANALYZE` actually performs the modification. A transaction with `ROLLBACK` can be used to prevent persistent changes, but external side effects and sequence advancement may not be reversible.

### 2.3 JSON execution plans

The project uses `EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)` as its principal input format.

An example:

`EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) SELECT * FROM orders WHERE customer_id = 100;`

JSON representation is useful because it separates execution nodes and their properties into structured objects.

Important properties include:

| Property | Meaning |
|---|---|
| Node Type | Selected execution operation |
| Startup Cost | Estimated cost before the first output row |
| Total Cost | Estimated cost to complete the operation |
| Plan Rows | Estimated output rows |
| Actual Rows | Observed output rows per loop |
| Actual Loops | Number of executions of the node |
| Actual Total Time | Observed average total time per loop |
| Relation Name | Relation accessed |
| Index Name | Index used |
| Filter | Filter condition applied to rows |
| Index Cond | Condition used by an index operation |
| Shared Hit Blocks | Shared-buffer blocks found in memory |
| Shared Read Blocks | Shared-buffer blocks read into memory |
| Temp Read Blocks | Temporary blocks read |
| Temp Written Blocks | Temporary blocks written |
| Sort Method | Sorting implementation |
| Sort Space Type | Memory or disk |

## 3. Estimated Cost and Actual Execution Time

PostgreSQL estimates execution cost using internal cost parameters.

The cost is not measured in milliseconds.

Two important cost values are:

- Startup Cost: estimated cost before producing the first row.
- Total Cost: estimated cost of completing the node.

The optimizer compares alternative execution strategies using these estimates.

For example:

| Plan | Estimated total cost |
|---|---:|
| Sequential Scan | 850 |
| Index Scan | 650 |

The lower estimated cost does not automatically establish that an index scan will be faster in every execution environment.

Actual performance depends on data distribution, cache state, storage, concurrency, row visibility, parameter values and other runtime conditions.

Planning time and execution time must be interpreted separately.

A query may have inexpensive execution but expensive planning, particularly when complex joins and large alternative search spaces are involved.

## 4. Execution-Plan Tree Structure

An execution plan is a tree rather than a flat list of independent operations.

Example:

Hash Join
- Sequential Scan: orders
- Hash
  - Sequential Scan: customers

The two input branches provide rows to the join operation.

The parent operation combines their results according to the join condition.

The order in which nodes appear in textual output should not be interpreted as a chronological list of independent operations.

A child generally produces input for its parent, but execution can involve pipelining, materialization, rescanning and other mechanisms.

### 4.1 Parent-child relationships

The implementations traverse execution trees using recursive or iterative methods.

The Python implementation uses recursive JSON parsing and iterative flattening.

JavaScript constructs structured node objects and processes them through an event-driven diagnostic engine.

C++17 uses typed structures and iterative traversal.

Java 17 uses immutable records and iterative traversal with explicit validation.

PostgreSQL converts the JSON hierarchy into relational records with parent-child references.

## 5. Scan Operations

### 5.1 Sequential Scan

A Sequential Scan examines table pages and evaluates qualifying rows.

It can be appropriate when:

- A large proportion of the table is required.
- The relation is small.
- An index does not provide a selective access path.
- Sequential access is less expensive than repeated index and heap access.

A sequential scan is not automatically inefficient.

An index should not be introduced merely because a plan contains `Seq Scan`.

The relevant questions are:

- How many rows are estimated?
- How many rows are actually returned?
- How selective is the filter?
- How large is the relation?
- How many heap pages must be accessed?
- Is the query returning most of the table?

### 5.2 Index Scan

An Index Scan uses an index to identify qualifying tuples.

It can be effective when the query selects a relatively small proportion of the relation.

An index scan may still perform many heap accesses.

Random heap access can become expensive when qualifying rows are widely distributed.

### 5.3 Index Only Scan

An Index Only Scan attempts to retrieve required values directly from an index.

It can reduce heap access when the index contains all required columns and PostgreSQL can establish tuple visibility using visibility-map information.

An Index Only Scan does not guarantee zero heap fetches.

### 5.4 Bitmap Scans

Bitmap Index Scan and Bitmap Heap Scan operations use a bitmap to identify qualifying heap locations.

This can be beneficial when many tuples must be retrieved and a conventional index scan would produce substantial random heap access.

The choice depends on selectivity, relation size and the estimated cost of the alternative access paths.

## 6. Join Algorithms

Join operations combine rows from multiple input relations.

The three principal join algorithms are Nested Loop, Hash Join and Merge Join.

### 6.1 Nested Loop Join

A Nested Loop Join processes an outer input and repeatedly evaluates an inner input for matching rows.

Conceptually:

Outer input
- Obtain one outer row.
- Search the inner input for matching rows.
- Return qualifying combinations.
- Repeat for subsequent outer rows.

It is useful when the outer input is small and the inner input has an efficient index access path.

It can become expensive when the outer relation contains many rows and the inner relation must be repeatedly scanned.

The relevant factors include:

- Outer cardinality
- Inner cardinality
- Inner access method
- Actual loop count
- Predicate selectivity

The diagnostic implementations identify potentially expensive nested-loop workloads using child row counts.

Their row-combination calculation is a screening heuristic, not an exact PostgreSQL cost model.

### 6.2 Hash Join

A Hash Join generally builds a hash table from one input and probes it using the other input.

It is useful for equality joins when suitable hash operations are available.

Its performance depends on:

- Input cardinalities
- Hash-table size
- Memory availability
- Data distribution
- Hash batching
- Temporary disk activity

A hash operation may spill to temporary storage when the available memory is insufficient.

### 6.3 Merge Join

A Merge Join processes ordered inputs using join keys.

It can be efficient when inputs are already appropriately ordered or when the cost of obtaining that ordering is justified.

Sorting may be required when suitable ordering is unavailable.

The existence of a Merge Join does not establish that sorting is necessarily expensive. Its child operations must also be examined.

## 7. Cardinality Estimation

Cardinality refers to the number of rows produced by an operation.

PostgreSQL estimates cardinality during query planning.

The planner uses statistics, selectivity estimates, constraints and other information to predict intermediate result sizes.

The most useful comparison is between:

- Estimated rows: `Plan Rows`
- Actual rows: `Actual Rows`

A significant difference can cause the optimizer to select an unsuitable join algorithm or access path.

### 7.1 Estimation error

The implementations use a symmetric estimation-error factor:

`MAX(estimated_rows / actual_rows, actual_rows / estimated_rows)`

For nonzero values:

| Estimated rows | Actual rows | Error factor |
|---:|---:|---:|
| 100 | 100 | 1 |
| 100 | 500 | 5 |
| 1,000 | 100 | 10 |
| 10,000 | 100 | 100 |

An error factor of 10 indicates that one value is ten times the other.

The direction is also important.

- Under-estimation: actual rows exceed estimated rows.
- Over-estimation: estimated rows exceed actual rows.

An estimation error is a diagnostic signal, not proof of a database defect.

### 7.2 Actual Rows and Actual Loops

PostgreSQL generally reports `Actual Rows` as an average number of rows per execution of the node.

`Actual Loops` identifies how many times the node was executed.

Consequently:

`Total observed row production = Actual Rows × Actual Loops`

For example:

| Metric | Value |
|---|---:|
| Actual Rows | 100 |
| Actual Loops | 50 |
| Total row production across executions | 5,000 |

This distinction is especially important for Nested Loop operations.

The product is a useful measure of repeated row production, not necessarily the number of distinct output rows.

## 8. Filtering and Index Conditions

A plan can contain both `Filter` and `Index Cond`.

They represent different mechanisms.

### Index Cond

An Index Cond identifies a condition used by an index access operation.

It helps PostgreSQL identify qualifying index entries.

### Filter

A Filter is a condition evaluated against candidate tuples.

Rows failing the filter are discarded.

A filter can be applied after an index has identified candidate rows.

A large difference between rows entering an operation and rows leaving it can indicate substantial filtering.

The plan should be inspected together with the relevant relation statistics and predicate selectivity.

## 9. Sorting and Temporary Disk Usage

Sort operations arrange rows according to required ordering.

They can support:

- ORDER BY
- Merge Join
- DISTINCT
- Grouping
- Window functions

The execution plan can expose the sort method and sort-space information.

### Memory sorting

An in-memory sort uses available memory.

### External sorting

When the working set cannot be handled in available memory, PostgreSQL can use temporary files.

This can increase I/O and execution time.

Relevant indicators include:

- Sort Method
- Sort Space Type
- Sort Space Used
- Temp Read Blocks
- Temp Written Blocks

Hash operations can also spill to disk.

`work_mem` is a per-operation memory setting, not a guaranteed per-query memory ceiling. A query can have several memory-consuming operations, and concurrent sessions can multiply memory consumption.

Increasing `work_mem` indiscriminately can create memory pressure.

## 10. Buffer Statistics

Buffer statistics help distinguish cache activity from storage reads.

### Shared Hit Blocks

A shared-buffer hit means the requested block was already present in PostgreSQL shared buffers.

It does not establish that the underlying data was never read from storage.

### Shared Read Blocks

A shared read means PostgreSQL had to read the block into shared buffers.

The read may be satisfied by the operating-system page cache rather than physical storage.

Therefore, shared reads should not automatically be equated with physical disk reads.

### Temporary Blocks

Temporary reads and writes provide evidence of temporary-file activity.

They are useful when investigating external sorts and hash operations.

Buffer statistics should be interpreted with the complete plan and the system's cache and storage behavior.

## 11. Practical Plan-Reading Workflow

A disciplined workflow is more effective than examining individual cost numbers without context.

Plan examination follows this sequence:

1. Identify the root execution operation.
2. Determine the principal input relations.
3. Trace the child operations.
4. Identify scan methods.
5. Identify join algorithms.
6. Compare estimated and actual rows.
7. Examine repeated execution through loop counts.
8. Inspect filters and index conditions.
9. Examine sort and hash operations.
10. Review buffer and temporary I/O statistics.
11. Compare execution time with an earlier baseline.
12. Validate any proposed change using a new execution plan.

A simplified decision process:

Query
|
Optimizer estimates alternative strategies
|
Execution plan selected
|
Execution nodes process input
|
Runtime statistics collected
|
Estimated and actual behavior compared
|
Bottlenecks investigated
|
Modified query or database configuration evaluated
|
New execution plan measured

## 12. Python Implementation

File: `query_plan_analyzer.py`

The Python implementation emphasizes structured analytical inspection.

### Main components

| Component | Responsibility |
|---|---|
| `PlanNode` | Represents an individual execution node |
| `PlanParser` | Converts JSON into domain objects |
| `PlanAnalyzer` | Evaluates execution operations and diagnostic conditions |
| `Finding` | Represents a diagnostic result |
| `PlanReport` | Stores the complete analysis |
| `PlanReporter` | Displays and exports reports |

### Implemented mechanisms

The parser accepts PostgreSQL JSON execution plans and validates the document structure.

It constructs a tree of `PlanNode` objects.

The analyzer identifies:

- Sequential scans
- Index scans
- Index-only scans
- Nested Loop operations
- Hash Join operations
- Merge Join operations
- Cardinality mismatches
- Temporary disk activity
- Sort operations
- Shared-buffer reads

The report exporter uses a temporary file followed by replacement to reduce the risk of leaving a partially written report.

The implementation uses only Python standard-library modules.

### Run

- Execute the demonstration: `python query_plan_analyzer.py`
- Run validation: `python query_plan_analyzer.py --tests`
- Analyze a JSON plan: `python query_plan_analyzer.py --file plan.json`
- Export a report: `python query_plan_analyzer.py --file plan.json --output report.json`

## 13. JavaScript Implementation

File: `query-plan-analyzer.js`

The JavaScript implementation uses an event-driven architecture.

### Main components

| Component | Responsibility |
|---|---|
| `ExecutionNode` | Represents a validated execution node |
| `DiagnosticEngine` | Evaluates diagnostic rules |
| `PlanRepository` | Stores plan snapshots |
| `PlanService` | Manages asynchronous file processing |
| `PlanValidationError` | Represents invalid plan data |

### Event-driven diagnostics

`DiagnosticEngine` extends Node.js `EventEmitter`.

It emits:

- `finding`: when a diagnostic is produced.
- `analysisComplete`: when an entire plan has been analyzed.

This allows separate consumers to react to warnings and critical findings without coupling diagnostic evaluation to report presentation.

### Snapshot comparison

`PlanRepository` uses a `Map` to maintain plan snapshots.

It supports comparison of:

- Estimated total cost
- Execution time
- Number of plan nodes

The comparison is useful when examining the impact of query or indexing changes.

### Asynchronous processing

`PlanService` uses asynchronous file operations and `Promise.allSettled()` for independent plan processing.

A failed plan does not prevent other submitted plans from returning their results.

The file service applies a maximum file-size limit before parsing.

### Run

- Execute: `node query-plan-analyzer.js`
- Run tests: `node query-plan-analyzer.js --test`
- Analyze a plan: `node query-plan-analyzer.js --file plan.json`
- Export results: `node query-plan-analyzer.js --file plan.json --output report.json`

## 14. C++17 Implementation

File: `query_plan_analyzer.cpp`

The C++ implementation focuses on typed domain modeling and predictable traversal.

### Main structures

| Structure | Responsibility |
|---|---|
| `ExecutionMetrics` | Holds estimated and actual execution metrics |
| `PlanNode` | Represents an execution-tree node |
| `Finding` | Holds a diagnostic |
| `AnalysisConfig` | Defines analysis thresholds |
| `PlanValidator` | Validates execution metrics and tree structure |
| `PlanAnalyzer` | Executes diagnostic rules |

### Design decisions

`enum class` represents node types and finding severity.

`std::optional` represents metrics that may not be present, such as actual execution statistics from an ordinary EXPLAIN plan.

STL containers store child nodes and diagnostic results.

The analyzer uses iterative depth-first traversal rather than recursive traversal, avoiding unnecessary analysis-stack growth.

The implementation rejects:

- Negative costs
- Non-finite numeric values
- Invalid row counts
- Invalid loop counts
- Negative buffer metrics
- Excessive execution-tree depth

### Run

Compile:

`g++ -std=c++17 -O2 -Wall -Wextra -pedantic query_plan_analyzer.cpp -o query_plan_analyzer`

Execute:

`./query_plan_analyzer`

Run validation:

`./query_plan_analyzer --test`

## 15. Java 17 Implementation

File: `QueryPlanAnalyzer.java`

The Java implementation models plan analysis as an enterprise service.

### Main components

| Component | Responsibility |
|---|---|
| `Metrics` | Immutable execution metrics |
| `PlanNode` | Immutable execution-tree representation |
| `AnalysisPolicy` | Configurable diagnostic thresholds |
| `RuleRegistry` | Registers node-specific diagnostic rules |
| `PlanAnalysisService` | Coordinates plan validation and analysis |
| `SnapshotRepository` | Manages concurrent snapshot storage |
| `Comparison` | Represents differences between snapshots |

### Enterprise design

Java records provide immutable domain objects.

Collections are copied when constructing plan nodes and reports, preventing callers from modifying the underlying collection through an external reference.

`RuleRegistry` separates diagnostic policies from the execution service.

`SnapshotRepository` uses `ConcurrentHashMap` for concurrent snapshot access and `AtomicLong` for identifier allocation.

Snapshot comparison rejects plans belonging to different repositories.

This prevents misleading comparisons between unrelated execution environments.

### Run

Compile:

`javac QueryPlanAnalyzer.java`

Execute:

`java QueryPlanAnalyzer`

Run tests:

`java QueryPlanAnalyzer --test`

## 16. PostgreSQL Implementation

File: `query_plan_analysis.sql`

The PostgreSQL implementation stores execution plans and transforms their JSON representation into relational records.

It is intended for longitudinal plan analysis and database-performance reporting.

### 16.1 Relational model

The principal entities are:

| Table | Purpose |
|---|---|
| `repositories` | Stores repository identifiers |
| `database_queries` | Stores query identity and SQL text |
| `plan_snapshots` | Stores complete execution-plan documents |
| `plan_nodes` | Stores normalized execution-tree nodes |
| `analysis_findings` | Stores diagnostic results |

Relationships:

Repository
|
+-- Database Queries
    |
    +-- Plan Snapshots
        |
        +-- Plan Nodes
        |
        +-- Analysis Findings

### 16.2 JSONB storage

`plan_snapshots.plan_document` preserves the complete execution-plan document.

JSONB is useful because execution plans have nested structures and node properties vary according to the selected operation.

The normalized `plan_nodes` table provides efficient relational querying and aggregation.

The two representations serve different purposes:

- JSONB preserves the original plan.
- Relational node records support structured analysis.

### 16.3 Plan ingestion

`ingest_execution_plan()` validates and stores a JSON execution plan.

It uses a recursive CTE to traverse nested `Plans` arrays.

Each node receives a path identifier.

For example:

| Node path | Meaning |
|---|---|
| `0` | Root node |
| `0.1` | First child |
| `0.2` | Second child |
| `0.2.1` | First child of the second child |

Parent references are resolved after node insertion.

The ingestion operation participates in the surrounding transaction. Invalid documents or metrics cause the transaction to fail rather than leaving an incomplete snapshot.

### 16.4 Diagnostic processing

`analyze_plan_snapshot()` evaluates each stored node.

It identifies:

- Sequential scans
- Index access operations
- Join algorithms
- Cardinality-estimation errors
- Disk spills
- Physical buffer reads
- Sort operations

Findings are stored independently of the source plan.

Repeated analysis of a snapshot replaces its previous findings.

### 16.5 Reporting

The SQL script provides:

- `execution_plan_tree`
- `query_plan_history`
- `cardinality_evaluation`
- `snapshot_node_summary`
- `critical_plan_findings`

The `compare_plan_snapshots()` function compares estimated costs and observed execution times for snapshots of the same query.

### 16.6 Database integrity and performance

Primary keys identify records.

Foreign keys preserve relationships between repositories, queries, snapshots, nodes and findings.

Check constraints reject invalid metric values.

Indexes support query-history retrieval, node inspection and severity-based reporting.

The GIN index on JSONB supports applicable JSON containment and path-oriented queries.

## 17. Reading Two Execution Plans

Consider two alternative access strategies for an orders query.

| Metric | Baseline | Candidate |
|---|---:|---:|
| Root operation | Hash Join | Index Scan |
| Estimated total cost | 850 | 650 |
| Execution time | 18.5 ms | 12.0 ms |
| Estimated rows | 5,000 | 5,000 |
| Actual rows | 4,800 | 4,800 |

The candidate shows lower estimated cost and observed execution time in this sample.

The difference is:

`12.0 - 18.5 = -6.5 ms`

The negative result represents an observed reduction in execution time.

This comparison is illustrative. It does not establish that an index scan is universally preferable to a hash join.

The two plans must represent comparable workloads and execution conditions before performance differences can be attributed to a particular change.

## 18. Common Interpretation Errors

| Incorrect interpretation | Correct interpretation |
|---|---|
| Sequential Scan always means poor performance | It can be the most efficient access method |
| Index Scan is always faster | Index access can involve substantial heap I/O |
| Lowest cost means fastest execution | Cost is an optimizer estimate, not milliseconds |
| Actual Rows always means total rows across loops | Actual Rows is generally reported per loop |
| Shared Read Blocks always mean physical disk reads | Operating-system caching can satisfy reads |
| Hash Join is always better than Nested Loop | Join suitability depends on inputs and access paths |
| Disk sort always proves a bad query | The workload and memory requirements must be examined |
| More indexes always improve performance | Indexes add storage and write-maintenance costs |
| An estimation error proves outdated statistics | Data skew, correlations and parameter sensitivity can also contribute |

## 19. Limitations and Interpretation Boundaries

The diagnostic thresholds in the five implementations are configurable heuristics.

They are not substitutes for PostgreSQL's optimizer cost model.

The implementations do not independently reconstruct every internal planner decision.

The Python, JavaScript and PostgreSQL examples process PostgreSQL JSON plans. The C++ and Java programs demonstrate equivalent typed execution-plan models using internally constructed sample data.

The PostgreSQL ingestion procedure supports standard JSON execution trees and validates the main node structure. It is not a complete replacement for PostgreSQL's own plan parser.

The examples do not implement:

- Complete PostgreSQL planner-cost reconstruction
- Automatic index creation
- Automatic query rewriting
- Workload-wide concurrency simulation
- Exact CPU utilization attribution
- Complete parallel-worker accounting
- Every PostgreSQL node-specific property
- Production-grade plan normalization across PostgreSQL versions

Actual execution behavior can also vary with parameter values, statistics, configuration, concurrent transactions, cache state and hardware.

## 20. Practical Engineering Considerations

Execution-plan analysis should be performed with representative data and realistic query parameters.

Important operational considerations include:

- Capture both estimated and actual execution plans.
- Preserve the SQL statement and query identity.
- Record PostgreSQL version and relevant configuration.
- Avoid comparing plans from incompatible workloads.
- Monitor changes in row estimates.
- Examine loop counts for repeatedly executed nodes.
- Distinguish buffer hits from storage reads.
- Investigate temporary-file activity.
- Evaluate query latency alongside estimated cost.
- Repeat measurements to reduce the influence of transient conditions.
- Protect captured SQL and execution plans because they may contain sensitive schema and operational information.

A successful optimization should be supported by measured improvements, preserved query correctness and acceptable resource consumption.

## 21. Technical Concepts Demonstrated

| Concept | Implementation |
|---|---|
| JSON plan parsing | Python, JavaScript, PostgreSQL |
| Tree traversal | All five implementations |
| Cardinality estimation | All five implementations |
| Sequential and index scans | All five implementations |
| Join algorithm classification | All five implementations |
| Buffer analysis | All five implementations |
| Temporary disk activity | All five implementations |
| Configurable diagnostic rules | Python, JavaScript, C++17, Java 17 |
| Event-driven processing | JavaScript |
| Immutable domain objects | Java 17 |
| Typed domain modeling | C++17 and Java 17 |
| Concurrent snapshot storage | JavaScript and Java 17 |
| Relational persistence | PostgreSQL |
| Recursive JSON traversal | PostgreSQL |
| Historical plan comparison | JavaScript, Java 17, PostgreSQL |
| Structured report export | Python and JavaScript |
| Input validation | All five implementations |

The central distinction throughout the project is between the optimizer's estimated execution strategy and the operations actually observed during query execution. Reliable plan interpretation requires examining both, understanding their relationships, and validating performance changes under comparable execution conditions.
