# Transaction Engineering Project: Design and Test Concurrent Transaction Workloads

## 1. Project Overview

This project examines the engineering of concurrent database transactions through a financial account-transfer system.

The primary objective is to design, execute, measure, and validate transaction workloads under concurrent execution.

A transaction represents a logically complete unit of work. Concurrent transaction processing allows multiple operations to execute during overlapping periods while maintaining database consistency.

The project investigates:

- Transaction lifecycle and atomicity.
- Concurrent execution and synchronization.
- Transaction isolation and consistency.
- Lock management and deadlocks.
- Optimistic and pessimistic concurrency control.
- Transaction rollback and failure recovery.
- Idempotency and duplicate-request prevention.
- Workload generation and performance measurement.
- Database integrity and auditability.

All five implementations use account transfers as the common domain scenario while applying different engineering approaches.

## 2. Transaction Engineering Fundamentals

### 2.1 Transaction

A transaction is a sequence of database operations treated as one logical unit.

Consider a transfer of ₹1,000 from Account A to Account B.

The transaction performs two operations:

1. Debit ₹1,000 from Account A.
2. Credit ₹1,000 to Account B.

Both operations must succeed together. A successful debit without the corresponding credit creates an inconsistent financial state.

The transaction must therefore commit both changes or roll back both changes.

### 2.2 ACID Properties

| Property | Meaning | Application |
|---|---|---|
| Atomicity | All operations succeed or none do | Both account updates commit together |
| Consistency | Integrity constraints remain satisfied | Total account balances remain unchanged |
| Isolation | Concurrent transactions behave according to the selected isolation level | Conflicting transfers cannot produce invalid balances |
| Durability | Committed changes survive failures according to database durability guarantees | Completed transfers remain recorded |

ACID properties describe transaction guarantees. They are not performance measurements.

### 2.3 Transaction Lifecycle

The project uses the following conceptual lifecycle:

PENDING
  |
  v
VALIDATION
  |
  v
LOCK ACQUISITION
  |
  v
EXECUTION
  |
  +------> ROLLED_BACK
  |
  v
COMMIT
  |
  v
COMMITTED

A failed transaction may require retrying, depending on its failure category.

A transaction rejected because of insufficient funds should not be retried automatically without a change in business conditions.

A transaction interrupted by a serialization conflict may be safely retried when its operation is designed for retry.

## 3. Concurrent Transaction Workloads

### 3.1 Definition

A concurrent transaction workload consists of multiple transactions executed by overlapping threads, processes, database sessions, or distributed clients.

A workload can contain:

- Read-only transactions.
- Read-write transactions.
- Write-write conflicts.
- Transactions accessing independent records.
- Transactions accessing shared records.
- Long-running transactions.
- Short-running transactions.
- Transactions that fail or require retry.

Concurrency is not equivalent to parallelism.

Concurrency describes overlapping execution. Parallelism describes simultaneous execution on multiple processing resources.

### 3.2 Workload Characteristics

| Parameter | Description |
|---|---|
| Transaction count | Total operations submitted |
| Worker count | Number of concurrent workers |
| Arrival rate | Frequency of transaction submissions |
| Execution time | Duration of an individual transaction |
| Throughput | Successfully processed transactions per unit time |
| Latency | Time taken by an individual transaction |
| Contention | Competition for shared resources |
| Abort rate | Proportion of transactions that do not commit |
| Retry rate | Frequency of repeated transaction attempts |

A useful workload experiment changes one parameter at a time.

For example, compare 1, 4, 8, 16, and 32 workers while maintaining the same transaction distribution.

This helps identify the relationship between concurrency and transaction performance.

## 4. Concurrency Control

### 4.1 Pessimistic Concurrency Control

Pessimistic concurrency control assumes that conflicting operations may occur and protects shared resources before modification.

The Python, JavaScript, C++, and Java implementations use account-level mutual exclusion.

In PostgreSQL, row-level locks provide the corresponding database mechanism.

For example, PostgreSQL supports:

- `SELECT FOR UPDATE`
- `SELECT FOR NO KEY UPDATE`
- `SELECT FOR SHARE`
- `SELECT FOR KEY SHARE`

The SQL implementation uses `SELECT FOR UPDATE` to protect both accounts during a transfer.

The primary benefit is straightforward protection against conflicting modifications.

The tradeoff is lock contention. Transactions that require the same account rows may wait for one another.

### 4.2 Optimistic Concurrency Control

Optimistic concurrency control assumes that conflicts are relatively uncommon.

A transaction reads a record and its version number, performs its calculations, and checks whether the version has changed before committing its modification.

Conceptually:

1. Read account balance and version.
2. Calculate the new balance.
3. Validate the original version.
4. Apply the update if validation succeeds.
5. Retry or abort if validation fails.

The Python, JavaScript, C++, and Java models include version fields.

The account-level locks provide atomicity in these implementations. The version checks demonstrate optimistic validation but do not constitute a fully lock-free optimistic transaction implementation.

In a database implementation, conditional updates or transaction isolation mechanisms can provide version-based conflict detection.

### 4.3 Lock Ordering

Deadlocks can occur when transactions acquire resources in inconsistent orders.

For example:

- Transaction A locks Account 1 and waits for Account 2.
- Transaction B locks Account 2 and waits for Account 1.

Neither transaction can proceed.

The implementations address this problem through deterministic account-lock ordering.

Accounts are acquired in ascending identifier order.

The C++ implementation uses `std::scoped_lock`, which safely acquires multiple mutexes.

The PostgreSQL implementation explicitly orders row-lock acquisition.

Deterministic ordering reduces application-created deadlocks but does not eliminate every possible database deadlock.

### 4.4 Isolation Levels

PostgreSQL provides three standard transaction isolation levels relevant to this project.

| Isolation level | Main behavior | Engineering consideration |
|---|---|---|
| READ COMMITTED | Each statement receives a fresh committed snapshot | Repeated reads may observe different committed data |
| REPEATABLE READ | Maintains a transaction-level snapshot | Concurrent modifications may produce serialization failures |
| SERIALIZABLE | Enforces behavior equivalent to some serial execution order | Serialization failures require transaction retries |

PostgreSQL implements SERIALIZABLE isolation using Serializable Snapshot Isolation.

A transaction can be aborted even when individual SQL statements appear valid because the combined execution pattern cannot be safely serialized.

Applications must handle SQLSTATE `40001`.

Deadlocks are reported using SQLSTATE `40P01`.

These conditions are different from business validation failures.

## 5. Transaction Failure Management

### 5.1 Failure Categories

| Failure | Example | Appropriate response |
|---|---|---|
| Validation failure | Negative transaction amount | Reject request |
| Business failure | Insufficient funds | Roll back |
| Concurrency conflict | Stale version | Retry when safe |
| Deadlock | Circular lock dependency | Retry complete transaction |
| Serialization failure | Non-serializable execution | Retry complete transaction |
| Infrastructure failure | Database connection interruption | Determine commit outcome before retrying |
| Duplicate request | Network retry of an existing transfer | Return the original result |

A production transaction system must distinguish these failures.

Blind retries can increase database load and cause duplicate business operations.

### 5.2 Atomicity and Rollback

Rollback restores the database state when a transaction fails before commit.

The SQL implementation performs account updates and ledger inserts within the same transaction.

If a statement fails, the transaction must not leave a partial transfer.

The Python, JavaScript, C++, and Java implementations stage and validate account changes before applying the updates while holding the relevant locks.

### 5.3 Idempotency

Idempotency ensures that repeating the same logical request does not produce multiple business effects.

For example, a client may submit a transfer request and lose its network connection before receiving the response.

The client cannot safely assume that the transaction failed.

It may submit the request again.

An idempotency key allows the transaction system to recognize the original operation and return its existing result.

The JavaScript, Java, and PostgreSQL implementations demonstrate idempotency-key handling.

A production database implementation should enforce idempotency using a unique constraint and ensure that concurrent duplicate requests cannot execute the business operation twice.

The idempotency key must be associated with the original request parameters.

Reusing a key for a different amount or account combination must be rejected.

## 6. Python Implementation

The Python program models a concurrent transfer-processing engine using standard-library concurrency features.

### Main components

| Component | Responsibility |
|---|---|
| `Account` | Stores account balance, version, and synchronization lock |
| `TransactionRecord` | Captures transaction state and execution metrics |
| `TransactionEngine` | Coordinates transfer processing and consistency validation |
| `run_concurrent_workload` | Generates and executes concurrent transactions |
| `run_tests` | Executes validation and concurrency tests |

### Important mechanisms

**Thread synchronization**

`threading.RLock` protects individual account state.

The transfer operation acquires both account locks before changing either balance.

**Deadlock avoidance**

Account locks are acquired in deterministic identifier order.

**Version validation**

Account versions are checked before updates.

**Financial consistency**

The invariant checker verifies that:

- No account has a negative balance.
- The total of all account balances remains unchanged.

**Workload measurement**

The program measures execution time, transaction throughput, and individual transaction latency.

### Limitations

Python threads are useful for demonstrating synchronization and I/O-oriented workloads.

The Global Interpreter Lock affects CPU-bound Python execution. Consequently, this implementation should not be treated as a benchmark of database transaction throughput or CPU parallelism.

The in-memory model also does not provide crash durability.

## 7. JavaScript Implementation

The JavaScript implementation uses asynchronous execution and event-driven transaction monitoring.

### Main components

| Component | Responsibility |
|---|---|
| `Account` | Stores account state and synchronization primitive |
| `Mutex` | Serializes access to an account |
| `TransactionEngine` | Executes transfers and manages idempotency |
| `EventEmitter` | Publishes transaction lifecycle events |
| `runWorkload` | Schedules concurrent asynchronous operations |

### Important mechanisms

**Promise-based execution**

Workers execute asynchronous operations using `Promise.all`.

**Mutex synchronization**

Each account has a mutex. A transfer acquires both account mutexes before modifying balances.

**Event-driven monitoring**

The engine publishes `committed` and `completed` events.

These events can support monitoring, audit processing, and operational metrics.

**Idempotency**

Repeated requests with identical keys return the original transaction promise.

A key reused with different request parameters is rejected.

**Integer-based currency**

Balances are represented as integer minor currency units.

This avoids common floating-point arithmetic problems in financial calculations.

### Limitations

Node.js executes JavaScript callbacks through its event loop.

Asynchronous concurrency does not automatically imply CPU parallelism.

The in-memory implementation does not coordinate transactions across multiple Node.js processes or database servers.

A distributed deployment requires database-backed synchronization and durable idempotency records.

## 8. C++17 Implementation

The C++ implementation focuses on resource synchronization and concurrent execution.

### Main components

| Component | Responsibility |
|---|---|
| `Account` | Represents an independently synchronized account |
| `Transaction` | Stores transaction state and execution metrics |
| `TransactionEngine` | Manages account access and transfer operations |
| `executeWorkload` | Distributes operations across worker threads |
| `runTests` | Validates transaction correctness |

### Important mechanisms

**Mutex protection**

Each account owns a `std::mutex`.

**Scoped lock acquisition**

`std::scoped_lock` acquires both account mutexes.

This avoids manually implementing lock ordering for the transfer operation.

**Atomic workload scheduling**

`std::atomic` distributes transaction indexes among worker threads.

**STL containers**

`std::map` provides deterministic account ordering, while `std::vector` stores transaction records.

**Execution measurement**

`std::chrono` measures elapsed time and transaction latency.

### Complexity considerations

Account lookup through the ordered map requires approximately \(O(\log A)\) time, where \(A\) is the number of accounts.

Each transfer performs a constant number of balance operations and lock acquisitions after account lookup.

A consistent snapshot requires acquiring all account locks and takes \(O(A)\) operations.

The principal performance limitation is lock contention on frequently accessed accounts.

### Limitations

The C++ implementation provides in-memory synchronization rather than durable transaction processing.

It does not provide database crash recovery, distributed locking, or persistent transaction logs.

## 9. Java 17 Implementation

The Java implementation models an enterprise transaction service using explicit domain types and service boundaries.

### Main components

| Component | Responsibility |
|---|---|
| `TransactionRequest` | Immutable validated transfer request |
| `TransactionResult` | Immutable execution result |
| `Account` | Encapsulates account state |
| `AccountRepository` | Provides account lookup and registration |
| `TransactionService` | Coordinates business transactions |
| `WorkloadRunner` | Manages concurrent workload execution |

### Important mechanisms

**Records**

Java records represent immutable request, result, and metrics structures.

**Concurrent collections**

`ConcurrentHashMap` supports concurrent account lookup and idempotency storage.

**Thread pools**

`ExecutorService` manages a bounded number of worker threads.

**Explicit locking**

`ReentrantLock` protects account modifications.

**Custom exceptions**

Transaction exceptions distinguish business failures from retryable transaction failures.

**Service separation**

The repository, transaction service, and workload runner have distinct responsibilities.

This structure resembles a service-oriented enterprise application.

### Enterprise considerations

A production implementation would normally separate:

- Request validation.
- Authorization.
- Transaction execution.
- Persistence.
- Audit logging.
- Retry coordination.
- Monitoring.
- API response handling.

The example demonstrates these responsibilities at the transaction-engine level without introducing a framework dependency.

The in-memory idempotency map is not durable and does not provide distributed deduplication across multiple application instances.

## 10. PostgreSQL Implementation

The SQL implementation models persistent transaction processing using relational structures and PostgreSQL-specific mechanisms.

### Database entities

| Entity | Purpose |
|---|---|
| `accounts` | Account identities and balances |
| `transactions` | Transaction requests and lifecycle state |
| `transaction_ledger` | Debit and credit entries |
| `workload_runs` | Workload execution configuration |
| `workload_events` | Individual workload events |

### Relational structure

Accounts
  |
  +---- Transactions
  |        |
  |        +---- Transaction Ledger
  |
  +---- Account Balance and Version

Workload Runs
  |
  +---- Workload Events
           |
           +---- Transactions

### Primary and foreign keys

Primary keys uniquely identify records.

Foreign keys ensure that transactions reference existing accounts and ledger entries reference existing transactions.

Unique constraints prevent duplicate account numbers, transaction idempotency keys, and duplicate account entries for a transaction.

### Check constraints

The database enforces:

- Positive transfer amounts.
- Nonnegative account balances.
- Different source and destination accounts.
- Valid transaction states.
- Valid ledger entry types.
- Nonnegative retry counts.

These constraints provide protection beyond application-level validation.

### Row-level locking

The `execute_transfer` function locks both accounts using `FOR UPDATE`.

The locks remain held until the surrounding transaction commits or rolls back.

The function orders account locking by account identifier to reduce deadlock risk.

### Double-entry ledger

A successful transfer creates two ledger entries:

| Account | Entry | Amount |
|---|---|---:|
| Source | DEBIT | ₹1,000 |
| Destination | CREDIT | ₹1,000 |

The sum of the signed entries must equal zero.

This provides a useful financial integrity check.

The ledger stores the resulting balance after each entry, making it possible to examine account-level transaction history.

### Database triggers

The account trigger validates balance changes and updates version information.

The ledger trigger verifies that entries correspond to a pending transaction and use the correct account and amount.

Triggers are used for integrity enforcement rather than replacing the transaction service.

### Views and analytical queries

`transaction_integrity_report` evaluates ledger completeness and balance neutrality.

`workload_transaction_summary` aggregates workload execution information.

The CTE-based account activity query provides account-level debit, credit, and transaction counts.

### Transaction isolation experiments

The SQL implementation describes the differences among READ COMMITTED, REPEATABLE READ, and SERIALIZABLE.

The isolation level must be selected according to the application's consistency requirements and expected contention.

A successful transfer under READ COMMITTED does not establish that every possible multi-statement business workflow is safe from anomalies.

SERIALIZABLE provides stronger execution guarantees but may increase retry requirements.

## 11. Performance Engineering

### 11.1 Throughput

Throughput measures the number of completed transactions per second.

\[
Throughput =
\frac{Completed\ Transactions}{Elapsed\ Time}
\]

For example, if 10,000 transactions complete in 5 seconds:

\[
Throughput = \frac{10,000}{5}
= 2,000\ transactions/second
\]

Submitted transactions should not automatically be counted as successful transactions.

A meaningful benchmark reports committed, rolled-back, and failed operations separately.

### 11.2 Latency

Transaction latency measures the time between transaction submission and completion.

Important measurements include:

- Average latency.
- Median latency.
- 95th-percentile latency.
- 99th-percentile latency.
- Maximum latency.

Percentile measurements are important because averages can conceal slow transactions.

### 11.3 Lock Contention

Lock contention occurs when transactions wait for resources held by other transactions.

Common causes include:

- Frequently accessed accounts.
- Long-running transactions.
- Excessive transaction duration.
- Large lock footprints.
- Inconsistent lock acquisition order.

A workload with many independent accounts may achieve greater concurrency than one where every transaction accesses the same account.

### 11.4 Connection Pooling

Database applications should use bounded connection pools.

Creating an unlimited number of database connections can increase memory usage, scheduling overhead, and lock contention.

The maximum number of active connections should be selected based on database capacity and workload behavior.

### 11.5 Indexing

Indexes support transaction retrieval and reporting.

The SQL implementation includes indexes for:

- Transaction status and creation time.
- Source account history.
- Destination account history.
- Ledger account history.
- Workload event retrieval.

Indexes improve relevant queries but introduce additional write overhead.

Index selection should be validated using execution plans and representative workload data.

## 12. Transaction Testing Strategy

The project includes several fundamental correctness tests.

| Test | Expected behavior |
|---|---|
| Successful transfer | Both balances change correctly |
| Insufficient funds | Transaction rolls back |
| Negative amount | Request rejected |
| Self-transfer | Request rejected |
| Duplicate request | Original result returned where idempotency is implemented |
| Concurrent transfers | No lost balance updates |
| Account consistency | Total balance remains unchanged |
| Lock ordering | Conflicting transfers avoid application-created circular lock dependencies |
| Arithmetic overflow | Transaction rejected |
| Invalid account | Account lookup fails safely |

### Concurrency testing

A meaningful database concurrency experiment requires multiple independent sessions.

A single session executing sequential statements does not demonstrate database-level concurrent transaction behavior.

A useful experiment should compare:

| Experiment | Workers | Isolation |
|---|---:|---|
| A | 1 | READ COMMITTED |
| B | 4 | READ COMMITTED |
| C | 8 | READ COMMITTED |
| D | 16 | READ COMMITTED |
| E | 8 | REPEATABLE READ |
| F | 8 | SERIALIZABLE |

Keep the transaction distribution and data volume consistent when comparing results.

Record successful commits, failures, retries, latency percentiles, throughput, and lock waits.

## 13. Important Engineering Distinctions

| Concept | Meaning |
|---|---|
| Transaction | Logical unit of work |
| Concurrency | Overlapping transaction execution |
| Parallelism | Simultaneous execution |
| Lock | Mechanism for coordinating access |
| Deadlock | Circular dependency among resource waits |
| Isolation | Protection against conflicting transaction effects |
| Atomicity | All-or-nothing execution |
| Optimistic validation | Checking whether previously read state changed |
| Pessimistic locking | Acquiring protection before modifying shared state |
| Rollback | Reversal of uncommitted transaction changes |
| Commit | Successful completion of a transaction |
| Idempotency | Repeated logical requests produce one business effect |
| Throughput | Completed operations per unit time |
| Latency | Time required for an operation |

These concepts are related but are not interchangeable.

A transaction can be atomic without providing the strongest isolation level.

A lock can prevent concurrent modification without providing crash durability.

High throughput does not establish correctness.

A successful application-level response does not independently establish that the database commit completed.

## 14. Limitations and Production Considerations

The implementations are educational transaction engines, not complete banking systems.

Important production requirements include:

- Durable transaction records.
- Authentication and authorization.
- Encryption in transit and at rest.
- Database role separation.
- Durable idempotency management.
- Reliable commit-outcome recovery.
- Replication and backup procedures.
- Audit-log retention.
- Connection-pool management.
- Database failover handling.
- Distributed transaction coordination where genuinely required.
- Monitoring and alerting.
- Load testing against realistic data distributions.

The in-memory programs cannot guarantee persistence after process termination.

The PostgreSQL implementation provides transactional persistence, but the example does not constitute a complete production security, reconciliation, or regulatory framework.

The SQL idempotency implementation is intended for demonstration. A production implementation should also handle concurrent duplicate-key insertion by catching the unique-key conflict and retrieving the committed original result in a subsequent transaction.

The ledger trigger validates individual entries. Production ledger enforcement should also ensure that every committed transaction has exactly one debit and one credit and that committed ledger records cannot be modified or deleted through ordinary application permissions.

## 15. Expected Technical Outcomes

After executing the implementations, the principal verification criteria are:

1. Valid transfers modify both account balances.
2. Invalid transfers do not produce partial account updates.
3. Concurrent operations preserve the financial conservation invariant.
4. Account-level locking prevents conflicting in-memory modifications.
5. Deterministic lock ordering reduces deadlock risk.
6. Version checks illustrate optimistic concurrency validation.
7. Idempotency prevents repeated logical operations in the implementations that support it.
8. PostgreSQL row-level locking protects persistent account updates.
9. Ledger entries provide an auditable record of completed transfers.
10. Workload metrics expose the relationship between concurrency, latency, contention, and throughput.

The central engineering requirement is to preserve transaction correctness while increasing the number of concurrently processed operations.
