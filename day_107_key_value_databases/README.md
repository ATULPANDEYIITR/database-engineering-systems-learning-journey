# Key-Value Databases: Architecture and Access Patterns

## 1. Overview

A key-value database is a NoSQL data storage system that stores information as pairs consisting of a unique key and an associated value.

The key acts as an identifier used to retrieve, insert, update, or delete the corresponding value.

Unlike relational databases, which organize information into tables containing rows and columns, key-value databases primarily organize information around direct key-based access.

Example:

| Key | Value |
|---|---|
| user:101 | Alice |
| user:102 | Bob |
| product:101 | Laptop |
| config:theme | dark |
| session:101 | active |

A key-value database is particularly useful when applications require fast lookups, predictable access patterns, flexible data structures, and high-throughput operations.

## 2. Architecture

A typical key-value database contains several logical components.

### Key management

Keys uniquely identify stored records.

A key should be designed to support predictable access patterns.

Examples:

- user:101
- product:501
- session:abc123
- config:application:theme

Keys should be unique, consistent, and reasonably short.

### Value storage

Values contain the information associated with keys.

Depending on the database, values may contain:

- Strings
- Numbers
- Serialized JSON
- Binary data
- Application objects

The implementations in this repository use strings to maintain consistent behavior across programming languages.

### Storage engine

The storage engine manages the physical or logical representation of records.

Common storage structures include:

- Hash tables
- Log-structured merge trees (LSM trees)
- B-trees
- Distributed hash tables

The Python, JavaScript, C++, and Java implementations use hash-based in-memory storage.

The PostgreSQL implementation uses a relational table with a primary-key index to implement key-value behavior.

### Expiration management

Temporary records should not remain available indefinitely.

Time-to-live (TTL) assigns an expiration duration to a record.

Examples include:

- Authentication sessions
- Temporary access tokens
- Cached responses
- Short-lived application state

Expired records are treated as unavailable even when physical cleanup has not yet occurred.

### Access interface

Applications communicate with the database through operations such as:

- SET
- GET
- DELETE
- EXISTS
- SET_IF_ABSENT
- COMPARE_AND_SET

These operations define the application's data-access patterns.

## 3. Key-Value Access Patterns

### Direct key lookup

Retrieves a value using its exact key.

Example:

    GET user:101

Expected result:

    Alice

Average lookup complexity for hash-based implementations is O(1).

### Insert and update

Stores a value or replaces an existing value.

Example:

    SET user:101 Alice

This operation is commonly called an upsert when insertion and updating are combined.

### Conditional insertion

Inserts a record only when its key does not already exist.

Example:

    SET_IF_ABSENT session:101 active

This is useful for avoiding duplicate initialization and coordinating access to shared records.

### Compare-and-set

Updates a value only when its current value matches an expected value.

Example:

    COMPARE_AND_SET user:101 Alice UpdatedAlice

This operation helps prevent lost updates when multiple operations compete to modify the same record.

### TTL-based access

Associates an expiration duration with a key.

Example:

    SET session:101 active TTL 60

The record becomes unavailable after its expiration time.

### Prefix-based retrieval

Retrieves records sharing a common key prefix.

Example:

    user:101
    user:102
    user:103

Prefix-based retrieval can be useful for grouping records by entity type or application domain.

Unlike direct hash lookups, prefix retrieval generally requires examining multiple keys unless an appropriate ordered or specialized index is available.

### Pagination

Large result sets should be retrieved in manageable batches.

Example:

    PREFIX user: LIMIT 100 OFFSET 0

The implementations provide deterministic sorting before applying pagination.

For large production datasets, cursor-based pagination is generally preferable to large offsets.

## 4. Implementation Details

### Python

File name: key_value_database.py

The Python implementation uses:

- Dictionary for hash-based storage.
- RLock for thread-safe operations.
- Dataclass for immutable entry representation.
- Monotonic time for expiration calculations.
- Sorted prefix retrieval.
- Explicit key and value validation.

Run:

    python key_value_database.py

### JavaScript

File name: key_value_database.js

The JavaScript implementation uses:

- Map for key-value storage.
- Node.js performance timing for TTL.
- Buffer.byteLength for UTF-8 value-size validation.
- Native asynchronous timers for expiration testing.
- Map-based insertion and retrieval.

Run:

    node key_value_database.js

### C++17

File name: key_value_database.cpp

The C++ implementation uses:

- std::unordered_map for storage.
- std::mutex for synchronization.
- std::optional for missing values and optional expiration.
- std::chrono::steady_clock for TTL.
- std::vector for prefix-query results.
- std::sort for deterministic ordering.

Compile:

    g++ -std=c++17 -O2 -pthread key_value_database.cpp -o key_value_database

Run:

    ./key_value_database

On Windows:

    g++ -std=c++17 -O2 -pthread key_value_database.cpp -o key_value_database.exe
    .\key_value_database.exe

### Java 17

File name: KeyValueDatabase.java

The Java implementation uses:

- ConcurrentHashMap for concurrent storage access.
- Atomic map computation for compare-and-set.
- synchronized methods for capacity-sensitive insertion.
- System.nanoTime for expiration.
- Optional for missing values.
- Immutable result collections for prefix queries.

Compile:

    javac KeyValueDatabase.java

Run:

    java -ea KeyValueDatabase

The -ea option enables Java assertions.

### PostgreSQL

File name: key_value_database.sql

The SQL implementation uses:

- A dedicated kv_store schema.
- A primary-key constraint.
- An expiration index.
- An additional key-pattern index.
- PL/pgSQL functions.
- INSERT ... ON CONFLICT for upsert operations.
- Conditional UPDATE for compare-and-set.
- Transactions for consistent database operations.

Execute:

    psql -U postgres -d your_database -f key_value_database.sql

Replace your_database with an existing PostgreSQL database name.

## 5. Validation and Error Handling

All implementations include validation for important input conditions.

| Validation | Expected behavior |
|---|---|
| Empty key | Rejected |
| Key exceeding 512 characters | Rejected |
| Null key | Rejected |
| Value exceeding 1 MB | Rejected |
| Missing key | Returns no value |
| Invalid TTL | Rejected |
| Negative pagination limit | Rejected |
| Negative pagination offset | Rejected |
| Duplicate conditional insertion | Returns false |
| Incorrect compare-and-set value | Returns false |
| Expired record | Treated as unavailable |
| Capacity exceeded | Operation rejected |

The implementations also include executable assertions or test cases covering the main access patterns.

## 6. Complexity Analysis

Let:

- N = Number of stored records.
- K = Length of a key.
- V = Length of a value.
- M = Number of matching prefix records.
- L = Number of records returned.

| Operation | Average time complexity |
|---|---|
| SET | O(1) |
| GET | O(1) |
| DELETE | O(1) |
| EXISTS | O(1) |
| SET_IF_ABSENT | O(1) |
| COMPARE_AND_SET | O(1) |
| Prefix retrieval | O(N + M log M) |
| Pagination after sorting | O(1) additional slicing |
| Full expiration cleanup | O(N) |
| COUNT with expiration cleanup | O(N) |

The hash-based implementations offer expected constant-time direct access, assuming a suitable hash distribution.

The actual complexity of the PostgreSQL implementation depends on indexes, query plans, transaction isolation, table size, and storage conditions.

String hashing and comparison also introduce costs proportional to key or value length.

## 7. Technical Considerations

### In-memory versus persistent storage

The Python, JavaScript, C++, and Java implementations use in-memory storage.

Their data is lost when the application terminates.

Production key-value systems commonly provide persistence using mechanisms such as:

- Write-ahead logging.
- Append-only files.
- Periodic snapshots.
- Replication.
- Distributed storage.

The PostgreSQL implementation provides persistent database storage subject to its durability configuration.

### Consistency and concurrency

Concurrent operations require careful coordination.

The implementations use language-specific synchronization mechanisms for their in-memory operations.

The PostgreSQL implementation relies on database transactions, constraints, and row-level locking.

A production distributed key-value database may also need:

- Atomic operations.
- Version-based updates.
- Optimistic concurrency control.
- Replication consistency.
- Conflict resolution.

### Security

Production systems should implement:

- Authentication.
- Authorization.
- TLS encryption.
- Encryption at rest.
- Input validation.
- Request-size limits.
- Rate limiting.
- Audit logging.
- Secure secret management.

Database credentials should never be embedded in application source code.

The PostgreSQL demonstration uses parameterized function calls rather than constructing dynamic SQL statements from untrusted input.

### TTL limitations

The in-memory implementations use monotonic clocks to avoid problems caused by system clock adjustments.

The PostgreSQL implementation uses timestamp-based expiration.

Production systems should implement periodic cleanup and monitor the accumulation of expired records.

### Distributed architecture

Large-scale key-value databases may distribute records using consistent hashing or partition-based routing.

Important architectural considerations include:

- Data partitioning.
- Replication factor.
- Node failure recovery.
- Network latency.
- Hot-key distribution.
- Cache invalidation.
- Read and write consistency.
- Disaster recovery.

### Production database examples

Common key-value and key-value-oriented technologies include:

- Redis
- Amazon DynamoDB
- Riak
- Aerospike
- FoundationDB
- etcd

These systems offer different combinations of persistence, replication, consistency, transactions, indexing, and distributed access.

## 8. Testing Strategy

The included programs execute basic functional tests.

A more comprehensive production testing strategy should cover:

1. Empty and malformed keys.
2. Maximum supported value size.
3. Duplicate key insertion.
4. Missing-key retrieval.
5. Concurrent writes.
6. Concurrent conditional insertion.
7. Compare-and-set conflicts.
8. TTL expiration boundaries.
9. Large prefix-query datasets.
10. Pagination consistency.
11. Capacity exhaustion.
12. Process termination and persistence recovery.
13. Database transaction rollback.
14. Performance under read-heavy workloads.
15. Performance under write-heavy workloads.

For PostgreSQL, use EXPLAIN ANALYZE to inspect query execution plans.

For high-throughput applications, benchmark read latency, write latency, throughput, memory usage, and contention under realistic workloads.

## 9. Learning Outcomes

After completing this implementation, learners should understand:

- Key-value database architecture.
- Hash-based storage.
- Unique key management.
- Direct lookup and update operations.
- Conditional writes.
- Compare-and-set semantics.
- TTL and expiration management.
- Prefix-based retrieval.
- Pagination.
- Concurrent data access.
- PostgreSQL-based key-value modeling.
- Differences between in-memory and persistent storage.
- Performance and scalability considerations.

The central design principle is to organize data around the application's access patterns rather than forcing every workload into a relational data model.
