# Query Optimization: Joins, Predicates, Subqueries and Rewrites

## 1. Technical Scope

Query optimization is the process of selecting an efficient execution strategy for a relational query while preserving its logical result.

A database query describes the required result, not necessarily the physical sequence of operations used to produce it. The database optimizer evaluates alternative execution plans using information about table sizes, indexes, data distribution, available memory, join conditions, and estimated operation costs.

The implementations in this project examine four connected optimization areas:

- Join processing and join ordering.
- Predicate evaluation and predicate pushdown.
- Subquery evaluation and relational rewrites.
- Query planning, cost estimation, and execution.

The five implementations provide complementary perspectives. Python emphasizes relational simulation, JavaScript uses an event-driven planning model, C++17 implements a cost-oriented execution engine, Java 17 models enterprise query processing, and PostgreSQL demonstrates actual relational execution and database statistics.

## 2. Relational Query Processing

A relational query can be represented using relational algebra operators.

| Operator | Purpose |
|---|---|
| Scan | Read rows from a relation |
| Selection | Retain rows satisfying a predicate |
| Projection | Retain required columns |
| Join | Combine related rows from multiple relations |
| Semi-join | Retain outer rows having matching inner rows |
| Anti-join | Retain outer rows without matching inner rows |
| Aggregation | Calculate grouped values |
| Sort | Order the resulting rows |

A typical logical query is:

    Customers
        |
    Filter city = 'Lucknow'
        |
    Join Orders
        |
    Filter status = 'PAID'
        |
    Project customer_name, amount
        |
    Result

The physical execution plan may use a different sequence of operations when a transformation is valid and reduces the estimated execution cost.

### Logical and physical plans

A logical plan describes the relational operations required to obtain the result.

A physical plan specifies how those operations are executed.

For example, a logical inner join can be implemented through:

- Nested-loop join.
- Hash join.
- Merge join.

The logical relationship remains the same, but execution characteristics differ.

## 3. Join Optimization

A join combines rows using a relationship between columns.

Consider two relations:

**Customers**

| customer_id | customer_name |
|---:|---|
| 1 | Aarav |
| 2 | Meera |
| 3 | Kabir |

**Orders**

| order_id | customer_id | amount |
|---:|---:|---:|
| 101 | 1 | 1200 |
| 102 | 1 | 800 |
| 103 | 2 | 2500 |

An inner join on `customer_id` produces three rows. Aarav appears twice because two orders match the same customer.

This behavior is important when comparing joins with subquery predicates. A join can multiply outer rows, whereas an EXISTS predicate does not.

### 3.1 Nested-loop join

A nested-loop join compares rows from the outer relation with rows from the inner relation.

Conceptually:

    FOR EACH left row
        FOR EACH right row
            IF join condition matches
                EMIT combined row

Its approximate computational complexity is:

\[
O(N \times M)
\]

where:

- \(N\) is the number of outer rows.
- \(M\) is the number of inner rows.

It can be appropriate when one relation is very small or an indexed lookup makes repeated inner access inexpensive.

The implementations include nested-loop execution and a corresponding cost estimate.

### 3.2 Hash join

A hash join builds a hash table using one input and probes it using the other input.

    Build hash table from right relation
        |
    Read left relation
        |
    Calculate join key
        |
    Search hash table
        |
    Emit matching rows

Its expected computational complexity is approximately:

\[
O(N+M)
\]

This assumes suitable hashing behavior and sufficient memory.

Hash joins are effective for many equality joins. They require memory for the hash table and can become more expensive when spilling to disk is necessary.

The Python, JavaScript, C++17, and Java implementations provide hash-based join execution.

### 3.3 Merge join

A merge join processes two inputs ordered by their join keys.

It advances through both ordered relations, matching equal keys without repeatedly scanning the entire opposite input.

Its typical processing cost is linear after ordering:

\[
O(N+M)
\]

If the inputs are not already ordered, sorting introduces additional cost.

The PostgreSQL implementation includes an experiment that disables other join methods temporarily to inspect alternative planner behavior.

### 3.4 Join ordering

For multiple relations, the order in which joins are performed can substantially change intermediate result sizes.

Consider:

    Customers JOIN Orders JOIN OrderItems

Joining a highly selective customer relation with orders first may produce fewer intermediate rows than joining orders with a much larger relation first.

The optimizer estimates the cost of alternative orders and selects a comparatively inexpensive plan.

The Python and C++ implementations use dynamic-programming approaches for small join graphs. JavaScript and Java use cardinality-oriented source ordering.

For a graph containing \(n\) relations, subset-based dynamic programming can require approximately:

\[
O(2^n \cdot n^2)
\]

The number of candidate plans grows rapidly. Consequently, practical database optimizers use search-space restrictions, heuristics, and alternative planning strategies for larger queries.

### 3.5 Join cardinality estimation

A simplified equality-join estimate is:

\[
|R \bowtie S|
\approx
\frac{|R|\times|S|}
{\max(1,NDV_R,NDV_S)}
\]

Here, \(NDV\) represents the number of distinct values in a join column.

This estimate assumes a simplified distribution model. Real datasets can contain skew, correlated columns, NULL values, and uneven key frequencies.

PostgreSQL uses more sophisticated statistics and selectivity estimation mechanisms.

## 4. Predicate Optimization

A predicate determines which rows qualify for further processing.

For example:

`WHERE city = 'Lucknow'`

A selective predicate can reduce the amount of data passed to subsequent operators.

### 4.1 Predicate pushdown

Predicate pushdown moves a filter closer to the relation from which its columns originate.

Original logical plan:

    Scan Customers
          |
    Scan Orders
          |
        Join
          |
    Filter city = 'Lucknow'

Optimized logical plan:

    Scan Customers
          |
    Filter city = 'Lucknow'

    Scan Orders
          |
    Join

The objective is to reduce intermediate rows.

Predicate pushdown is generally useful when a filter can be evaluated independently on one input.

The implementations identify qualified columns and assign predicates to their corresponding table scans.

**Outer-join limitation:** Predicate movement across LEFT JOIN operations requires careful analysis. Moving a condition between an ON clause and a WHERE clause can change which NULL-extended rows survive. The implementations therefore avoid treating every outer-join predicate as freely movable.

### 4.2 Predicate selectivity

Selectivity represents the estimated fraction of rows that satisfy a predicate.

\[
Selectivity =
\frac{\text{Qualifying rows}}
{\text{Total rows}}
\]

For example, if 100,000 records contain 5,000 rows from Lucknow:

\[
Selectivity = \frac{5000}{100000}=0.05
\]

The estimated output is 5% of the original relation.

Highly selective predicates are frequently useful early in a query plan.

### 4.3 Sargable predicates

A sargable predicate can be used effectively with an appropriate index or access path.

An ordinary equality predicate:

`WHERE city = 'Lucknow'`

may use a B-tree index on `city`.

A function applied to the indexed column:

`WHERE lower(city) = 'lucknow'`

may require a matching expression index or another access strategy.

The PostgreSQL script compares these forms.

Predicate optimization also requires attention to:

- Data types.
- Implicit conversions.
- NULL semantics.
- Index selectivity.
- Expression evaluation.
- Parameter types.
- Data distribution.

### 4.4 Predicate ordering

For independent deterministic predicates, evaluating a selective and inexpensive predicate earlier can reduce subsequent processing.

Real database engines do not necessarily execute SQL predicates in their written order. The optimizer considers available transformations and execution costs.

Expressions with side effects, volatile functions, or errors require additional care because reordering may change observable behavior.

## 5. Subqueries and Relational Rewrites

A subquery is a query nested within another SQL statement.

Subqueries can express membership, existence, scalar calculations, and correlated relationships.

Some subqueries can be transformed into joins or grouped relations, allowing the optimizer to select more efficient execution strategies.

A rewrite must preserve the original query's semantics, particularly when duplicate rows, NULL values, and outer joins are involved.

### 5.1 EXISTS and semi-joins

EXISTS checks whether at least one matching row exists.

Example:

    SELECT customer_id, customer_name
    FROM customers c
    WHERE EXISTS (
        SELECT 1
        FROM orders o
        WHERE o.customer_id = c.customer_id
    );

The result contains each qualifying customer once.

A semi-join expresses this behavior relationally.

Its output consists of qualifying outer rows, not all combinations of matching outer and inner rows.

The implementations provide hash-based EXISTS transformations.

### 5.2 NOT EXISTS and anti-joins

NOT EXISTS retains outer rows without matching inner rows.

Example:

    SELECT c.customer_id, c.customer_name
    FROM customers c
    WHERE NOT EXISTS (
        SELECT 1
        FROM orders o
        WHERE o.customer_id = c.customer_id
    );

An anti-join is a natural relational representation.

The implementation builds a set of inner join keys and checks whether each outer key is absent.

### 5.3 IN and NULL semantics

IN checks whether a value belongs to the result of a set or subquery.

For example:

    SELECT customer_id
    FROM customers
    WHERE customer_id IN (
        SELECT customer_id
        FROM orders
    );

IN and EXISTS can produce equivalent filtering results under appropriate equality conditions.

NOT IN requires particular care.

SQL uses three-valued logic:

| Logical state | Meaning |
|---|---|
| TRUE | Condition is satisfied |
| FALSE | Condition is not satisfied |
| UNKNOWN | Condition cannot be determined |

If the subquery used by NOT IN contains NULL, a nonmatching comparison can evaluate to UNKNOWN.

A WHERE clause retains only TRUE results.

NOT EXISTS is often preferable for expressing anti-join behavior when NULL values may be present.

### 5.4 Correlated subqueries

A correlated subquery references columns from an outer query.

Example:

    SELECT
        c.customer_id,
        (
            SELECT SUM(o.total_amount)
            FROM orders o
            WHERE o.customer_id = c.customer_id
        ) AS customer_total
    FROM customers c;

The inner expression is logically associated with each outer customer.

A grouped rewrite calculates totals once per customer:

    SELECT
        c.customer_id,
        COALESCE(t.customer_total, 0)
    FROM customers c
    LEFT JOIN (
        SELECT
            customer_id,
            SUM(total_amount) AS customer_total
        FROM orders
        GROUP BY customer_id
    ) t
        ON t.customer_id = c.customer_id;

The LEFT JOIN preserves customers without matching orders.

COALESCE supplies the required zero value for missing aggregate results.

This rewrite can reduce repeated aggregate work, although actual performance depends on cardinality, indexing, and the database optimizer.

### 5.5 DISTINCT and duplicate preservation

A join can produce multiple rows for one outer record.

Replacing EXISTS with an ordinary join may therefore change the result.

For example, one customer with three matching orders produces three joined records.

If the intended result is one customer record, the rewrite must preserve that property through a semi-join or an appropriate DISTINCT operation.

Removing DISTINCT without proving uniqueness can introduce incorrect results.

## 6. Query Plan Construction

The implementations use plan nodes to represent operations.

A simplified plan contains:

| Plan operation | Responsibility |
|---|---|
| SCAN | Read a relation |
| FILTER | Evaluate predicates |
| HASH JOIN | Combine matching hash keys |
| NESTED LOOP JOIN | Compare candidate row pairs |
| PROJECT | Select required output columns |

The plan tree describes the relationships between operations.

For example:

    PROJECT
        |
    HASH JOIN
       / \
    FILTER FILTER
      |      |
     SCAN   SCAN

This representation separates the logical query description from its physical execution decisions.

### Estimated versus actual behavior

A query optimizer makes decisions using estimates.

Actual execution can differ because of:

- Incorrect cardinality estimates.
- Skewed values.
- Correlated predicates.
- Outdated statistics.
- Memory pressure.
- Cache state.
- Concurrent workload.
- Disk activity.

PostgreSQL's `EXPLAIN ANALYZE` reports actual execution information alongside plan estimates.

The difference between estimated and actual row counts is particularly useful for identifying estimation problems.

## 7. Implementation Architecture

### 7.1 Python

The Python implementation models relations through dataclasses and explicit relational operators.

| Component | Responsibility |
|---|---|
| Table | Schema and row validation |
| Predicate | SQL-like filtering |
| TableStatistics | Distinct-value and NULL counts |
| CostEstimator | Simplified operation costs |
| Scan | Qualified table access |
| Filter | Predicate evaluation |
| Join | Hash and nested-loop execution |
| Project | Output-column selection |
| Optimizer | Predicate placement and join ordering |

It also implements EXISTS, NOT EXISTS, and grouped aggregate rewrites.

Assertions verify important semantic properties.

The cost model is educational and should not be interpreted as a replacement for a database optimizer.

### 7.2 JavaScript

The JavaScript implementation uses Node.js classes, Maps, Sets, immutable query descriptions, and EventEmitter.

The query lifecycle is:

    QueryBuilder
        |
    QueryOptimizer
        |
    LogicalPlan
        |
    QueryExecutor
        |
    Execution Events
        |
    Query Results

Execution events provide visibility into query start, completion, and failure.

The asynchronous execution interface allows the engine to integrate into event-driven applications.

Its source catalog stores structured row data and simple distinct-value statistics.

The optimizer uses heuristic source ordering rather than exhaustive enumeration.

### 7.3 C++17

The C++ implementation focuses on a compact execution and cost-estimation engine.

Its important design elements include:

- `std::variant` for typed relational values.
- `std::unordered_map` for row storage.
- `std::unordered_set` for semi-join and anti-join membership.
- STL algorithms for filtering and plan construction.
- Dynamic programming for small join graphs.
- Explicit exception handling for invalid schemas and plans.

The hash join builds an index over the right input and probes it using left-side keys.

The implementation uses a limited type system and a simplified statistics model to keep the execution engine self-contained.

### 7.4 Java 17

The Java implementation emphasizes explicit domain modeling and immutable query structures.

Records represent:

- Column definitions.
- Predicate conditions.
- Table statistics.
- Cost estimates.
- Query specifications.
- Join conditions.
- Query results.
- Optimized plans.

The catalog separates schema registration from query planning.

The optimizer validates table aliases, estimates filtered cardinalities, and selects physical join methods.

The executor performs the selected operations and returns execution statistics.

The subquery rewriter uses generic methods, allowing semi-join and anti-join behavior to operate on different domain objects.

### 7.5 PostgreSQL

The SQL implementation provides an actual relational database environment.

Its schema includes:

| Table | Purpose |
|---|---|
| customers | Customer records |
| products | Product catalog |
| orders | Customer transactions |
| order_items | Product-level order details |
| query_execution_log | Recorded query performance observations |

The implementation uses:

- Primary keys.
- Foreign keys.
- Unique constraints.
- Check constraints.
- Composite indexes.
- Partial indexes.
- Extended statistics.
- Views.
- Common table expressions.
- SQL and PL/pgSQL functions.
- Stored procedures.
- Transactions.
- EXPLAIN and EXPLAIN ANALYZE.

The sample records support meaningful join, aggregation, filtering, and subquery experiments.

## 8. PostgreSQL Indexing Strategy

Indexes reduce the amount of data that must be examined for suitable access patterns.

The SQL implementation creates several types of B-tree indexes.

### Foreign-key indexes

Indexes on `orders.customer_id` and `order_items.order_id` support common joins and parent-row maintenance.

PostgreSQL does not automatically create an index on the referencing side of a foreign key.

### Composite indexes

The index:

`(customer_id, order_date DESC)`

supports queries that filter by customer and retrieve recent orders.

The order of indexed columns matters. A composite index is not equally useful for every possible combination of predicates.

### Partial indexes

The paid-order index:

`WHERE order_status = 'PAID'`

stores entries only for rows satisfying the predicate.

This can reduce index size and improve suitable paid-order queries.

The query predicate must be compatible with the partial-index condition for the planner to use it.

### Expression indexes

The query laboratory demonstrates `lower(city)` filtering.

An expression index can support this access pattern:

`CREATE INDEX ... ON customers (lower(city));`

An expression index adds maintenance and storage costs. It should be justified by an actual workload.

## 9. Database Statistics and Cost Estimation

PostgreSQL uses statistics collected by ANALYZE to estimate query cardinalities and selectivities.

Important information includes:

- Estimated row counts.
- Distinct-value counts.
- NULL fractions.
- Most common values.
- Histograms.
- Extended statistics.

Extended statistics help when multiple columns have dependencies or correlated distributions.

The SQL implementation creates multivariate statistics on order status and customer identifier.

Statistics are not guaranteed to describe every possible query distribution perfectly.

Regular ANALYZE operations help the planner use current information, especially after substantial data changes.

## 10. EXPLAIN and Execution Diagnostics

The PostgreSQL script includes:

`EXPLAIN`

Displays the estimated execution plan without running the query.

`EXPLAIN ANALYZE`

Executes the query and reports actual execution measurements.

`EXPLAIN (ANALYZE, BUFFERS, VERBOSE)`

Provides execution timing, buffer information, and detailed plan information.

Important plan attributes include:

| Attribute | Interpretation |
|---|---|
| Seq Scan | Sequential table scan |
| Index Scan | Index-based retrieval |
| Index Only Scan | Retrieval using index data where possible |
| Nested Loop | Nested-loop join |
| Hash Join | Hash-based join |
| Merge Join | Ordered-input join |
| Rows | Estimated or actual row count |
| Loops | Number of node executions |
| Buffers | Shared and other buffer activity |
| Planning Time | Time spent planning |
| Execution Time | Time spent executing |

A sequential scan is not automatically inefficient. It can be cheaper than an index scan when a large proportion of the table must be retrieved.

Likewise, an index scan is not automatically the best plan.

The complete execution strategy must be evaluated against the actual workload.

## 11. Query Rewriting Rules

The following table summarizes the transformations implemented in the project.

| Original construct | Possible optimized representation | Important condition |
|---|---|---|
| Filter above inner join | Predicate pushdown | Predicate references one input |
| EXISTS | Semi-join | Preserve outer-row semantics |
| NOT EXISTS | Anti-join | Preserve NULL semantics |
| Correlated SUM | Grouped aggregate and join | Preserve grouping and missing-row behavior |
| IN | Semi-join or membership test | Preserve SQL comparison semantics |
| Multiple joins | Reordered joins | Preserve valid join relationships |
| Unnecessary columns | Early projection | Retain columns needed by later operators |

Not every SQL transformation is universally valid.

Rewriting requires consideration of:

- NULL behavior.
- Duplicate preservation.
- Outer-join semantics.
- Aggregate behavior.
- Data types.
- Volatile expressions.
- Ordering and limiting.
- Window functions.

An optimizer must preserve query meaning rather than merely produce a lower estimated cost.

## 12. Performance and Complexity

| Operation | Typical complexity | Main consideration |
|---|---|---|
| Sequential scan | O(N) | Reads every row |
| Hash join | Expected O(N + M) | Memory and hashing |
| Nested-loop join | O(N × M) | Repeated comparisons |
| Merge join | O(N + M) after ordering | Sorting requirements |
| Hash-based EXISTS | Expected O(N + M) | Membership index |
| Hash-based anti-join | Expected O(N + M) | NULL handling |
| Hash aggregation | Expected O(N) | Grouping memory |
| Sort | O(N log N) | Memory and disk spill |
| Subset join ordering | Exponential search space | Number of relations |

These are simplified algorithmic estimates. Real database costs depend on storage access, memory, concurrency, data distribution, and implementation details.

## 13. Correctness and Failure Conditions

The implementations explicitly address several important failure conditions.

### Invalid schema

Unknown columns, duplicate definitions, invalid data types, and prohibited NULL values are rejected.

### Invalid predicates

Unsupported operators, incompatible values, and missing predicate columns produce errors.

### Disconnected joins

A join graph without a valid connecting relationship cannot produce a valid connected join order.

### Duplicate join keys

Hash joins preserve all matching row combinations. They do not incorrectly assume that every join key is unique.

### Empty relations

An empty input relation produces an empty result for an inner join.

### NULL values

Comparison predicates involving NULL do not qualify rows under ordinary WHERE semantics.

### Outer joins

Moving a predicate across an outer join without checking NULL preservation can change the result. Such transformations require explicit semantic analysis.

### Cost estimation errors

Simplified estimates may produce an incorrect choice of physical plan. Production systems require statistics, runtime monitoring, and workload-specific evaluation.

### Resource constraints

Hash joins and aggregations require memory. Large intermediate results may exceed available memory and cause disk-based processing.

## 14. Security and Production Considerations

Query optimization must operate within database security requirements.

Important controls include:

- Use parameterized queries for application-supplied values.
- Avoid constructing SQL through unsafe string concatenation.
- Apply least-privilege database roles.
- Validate identifiers separately from parameter values.
- Avoid exposing sensitive row data in diagnostic logs.
- Restrict access to execution plans where query details are confidential.
- Monitor expensive queries and resource consumption.
- Apply transaction boundaries to multi-statement updates.
- Use appropriate statement timeouts.
- Avoid disabling planner features permanently without measured justification.

The SQL examples use fixed statements and controlled sample data. Application interfaces should bind external values using database parameters.

## 15. Running the Implementations

| Implementation | Runtime | Command |
|---|---|---|
| Python | Python 3.10+ | `python query_optimizer.py` |
| JavaScript | Node.js 18+ | `node query_optimizer.js` |
| C++17 | C++17 compiler | `g++ -std=c++17 -O2 -Wall -Wextra -pedantic query_optimizer.cpp -o optimizer` |
| Java | Java 17 | `javac QueryOptimization.java` followed by `java QueryOptimization` |
| PostgreSQL | PostgreSQL 15+ | Execute the SQL script in a dedicated database |

The Python, JavaScript, C++17, and Java implementations require no third-party libraries.

The PostgreSQL implementation creates its own `query_lab` schema and uses transactions for controlled data modifications.

## 16. Technical Limitations

The four application implementations are educational relational engines rather than full SQL database systems.

They do not implement a complete SQL parser, distributed query execution, transaction isolation, persistent storage, parallel operators, adaptive query optimization, or production-grade statistics collection.

Their cost models are simplified and should not be compared numerically with PostgreSQL's internal cost estimates.

The dynamic-programming implementations are intended for small join graphs.

The JavaScript and Java source-ordering heuristics are not substitutes for exhaustive cost-based optimization.

The PostgreSQL implementation is the practical reference for observing real database planner behavior. Its actual execution plans depend on the PostgreSQL version, configuration, statistics, available indexes, table size, and runtime environment.

The central engineering requirement across all five implementations is preservation of relational semantics while selecting an execution strategy that reduces unnecessary data processing and resource consumption.
