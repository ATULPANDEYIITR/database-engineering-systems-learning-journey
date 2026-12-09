# Caching Systems: Database Cache, Application Cache and Redis

## 1. Caching Architecture

Caching is a technique for temporarily storing frequently accessed data in a faster storage layer to reduce database queries, application response times, and infrastructure load.

A caching architecture commonly contains three layers:

| Layer | Description | Typical Technology |
|---|---|---|
| Database | Persistent source of truth | PostgreSQL, MySQL |
| Application Cache | Temporary memory within an application process | Python dictionaries, Java Maps, C++ containers |
| Distributed Cache | Shared cache accessible by multiple application instances | Redis |

### Architecture Flow

Client Request  
↓  
Application Server  
↓  
Application Cache (L1)  
↓ Cache Miss  
Distributed Cache (L2)  
↓ Cache Miss  
Persistent Database  
↓  
Populate Cache Layers  
↓  
Return Response

Each layer has different performance, consistency, availability, and storage characteristics.

## 2. Database Cache

A database cache stores frequently accessed query results or derived values to reduce repeated database operations.

Examples include:

- Product information.
- Customer profiles.
- Application configuration.
- Frequently requested reports.
- Aggregated business metrics.
- Reference and lookup tables.

### Database Caching Mechanisms

**Query Result Caching**

Stores the results of expensive database queries for reuse.

**Materialized Views**

Persist query results and refresh them periodically or when required.

**Buffer Cache**

Database systems use memory to retain frequently accessed data pages, reducing physical disk reads.

**Connection Pooling**

Maintains reusable database connections. It reduces connection establishment overhead but does not cache query results.

### PostgreSQL Implementation

The SQL implementation models a database-backed cache using:

- `database_cache` for cached values.
- `cache_configurations` for namespace policies.
- `application_cache_metadata` for application synchronization.
- `cache_events` for invalidation events.
- `cache_metrics` for performance measurements.

The `cache_get()` function retrieves unexpired entries and records hits or misses.

The `cache_set()` function inserts or updates cache entries using an upsert operation.

The `cleanup_expired_cache()` procedure removes expired entries.

### Database Cache Limitations

- Database access still incurs query-processing overhead.
- Cache tables consume database storage.
- Cache operations can compete with transactional workloads.
- Database-backed caching does not provide the same latency characteristics as an in-memory distributed cache.
- Cache invalidation must be coordinated with application instances.

A database cache is useful when persistence, transactional integration, and auditing are important.

## 3. Application Cache

An application cache stores data inside the memory of an application process.

It is generally faster than retrieving data from a database or remote cache because it avoids network communication.

Examples include:

- Frequently used configuration values.
- User preferences.
- Computed results.
- Reference data.
- Repeated API responses.
- Temporary application state.

### Characteristics

| Property | Application Cache |
|---|---|
| Storage | Application memory |
| Access | Direct memory access |
| Network overhead | None for local access |
| Sharing | Usually limited to one process |
| Persistence | Normally non-persistent |
| Expiration | Application-controlled |
| Scalability | Requires coordination across instances |

### Application Cache Implementation

The Python implementation uses:

- `OrderedDict` for ordered cache entries.
- `threading.RLock` for synchronization.
- `CacheEntry` dataclasses for stored values.
- `CacheStats` for operational metrics.
- Per-key locks for concurrent database loading.

The JavaScript implementation uses:

- `Map` for cache storage.
- `EventEmitter` for lifecycle events.
- `Promise` for asynchronous loading.
- `structuredClone()` for value isolation.
- `Concurrent` request coordination through an in-flight Promise registry.

The C++17 implementation uses:

- `std::unordered_map` for key-based lookup.
- `std::list` for recency ordering.
- `std::mutex` for synchronization.
- `std::optional` for cache misses.
- `std::chrono::steady_clock` for expiration.

The Java 17 implementation uses:

- `LinkedHashMap` with access ordering.
- Generic cache interfaces.
- Immutable product records.
- `CompletableFuture` for concurrent loading.
- `LongAdder` for metrics.

### Application Cache Limitations

- Data disappears when the application process terminates.
- Different application instances can contain different values.
- Memory is limited by the application runtime.
- Cache invalidation becomes more complicated in distributed deployments.
- Large cached objects can increase garbage collection or memory pressure.

Application caching is particularly useful for frequently accessed data that can be reconstructed from a persistent source.

## 4. Redis and Distributed Caching

<escape>Redis (Remote Dictionary Server)</escape> is an in-memory data structure store commonly used as a distributed cache, session store, messaging component, and temporary data platform.

Unlike a process-local application cache, Redis can be shared by multiple application servers.

### Redis Characteristics

| Feature | Description |
|---|---|
| Storage | Primarily memory-based |
| Data structures | Strings, hashes, lists, sets, sorted sets, streams |
| Expiration | Key-level TTL |
| Atomic operations | Supported |
| Counters | Atomic increment and decrement |
| Persistence | Optional RDB snapshots and AOF |
| Replication | Supported |
| High availability | Supported through Sentinel and Cluster configurations |
| Communication | Redis protocol |

### Important Redis Operations

| Operation | Purpose |
|---|---|
| `GET` | Retrieve a value |
| `SET` | Store a value |
| `DEL` | Delete a key |
| `EXISTS` | Check whether a key exists |
| `EXPIRE` | Set expiration |
| `TTL` | Inspect remaining expiration time |
| `INCR` | Increment an integer |
| `HSET` | Store hash fields |
| `HGET` | Retrieve hash fields |
| `LPUSH` | Insert into a list |
| `LRANGE` | Retrieve list elements |
| `SADD` | Add set members |
| `ZADD` | Add sorted-set members |

The JavaScript implementation provides a Redis-style abstraction with `GET`, `SET`, `DEL`, `EXISTS`, and `INCR` operations.

These operations are implemented using an in-memory Map. They demonstrate Redis concepts but do not communicate with an actual Redis server.

The PostgreSQL implementation similarly models Redis-style key/value records relationally. It does not implement the Redis protocol.

## 5. Cache Eviction Policies

A cache has limited storage capacity. When its capacity is reached, an eviction policy determines which existing entry should be removed.

### 5.1 Least Recently Used (LRU)

LRU removes the entry that has not been accessed for the longest time.

Example:

| Operation | Cache State |
|---|---|
| Insert A | A |
| Insert B | A, B |
| Access A | B, A |
| Insert C | B, A, C |
| Insert D (capacity 3) | A, C, D |

B is removed because it is the least recently accessed entry.

**Advantages:**
- Effective when recently accessed data is likely to be accessed again.
- Supports constant-time average lookup and recency updates with appropriate data structures.
- Suitable for many application workloads.

**Limitations:**
- Sequential scans can displace frequently reused entries.
- Recency tracking introduces metadata and synchronization overhead.

### 5.2 First In, First Out (FIFO)

FIFO removes the oldest inserted entry regardless of access frequency.

**Advantages:**
- Simple implementation.
- Low recency-tracking overhead.

**Limitations:**
- Frequently accessed entries can be removed.
- Does not account for access patterns.

### 5.3 TTL-Based Expiration

Time to Live (TTL) defines how long a cache entry remains valid.

For example:

- Session information: 15 minutes.
- Product information: 5 minutes.
- Application configuration: 30 minutes.
- Temporary verification data: a short application-defined period.

TTL can be represented as:

`Expiration Time = Creation Time + TTL`

An entry is expired when:

`Current Time >= Expiration Time`

TTL controls data lifetime, whereas eviction controls storage capacity. They solve different problems.

## 6. Cache Access Patterns

### 6.1 Cache-Aside

Cache-aside is an application-managed caching pattern.

Workflow:

1. Application requests a key from the cache.
2. If the key exists, return the cached value.
3. If the key is absent, query the database.
4. Store the database result in the cache.
5. Return the result.

Diagram:

Application  
↓  
Check Cache  
├── Hit → Return Cached Data  
└── Miss → Query Database  
             ↓  
          Populate Cache  
             ↓  
          Return Data

The Python, JavaScript, C++17, and Java 17 implementations demonstrate cache-aside behavior.

**Advantages:**
- The application controls cache population.
- Unused data does not need to be cached.
- Database persistence remains independent of cache availability.

**Limitations:**
- The first request after a miss incurs database latency.
- Cached values can become stale.
- Concurrent misses can create duplicate database requests.

### 6.2 Read-Through Cache

In read-through caching, the cache layer manages loading data from the underlying source when a requested entry is missing.

Workflow:

Application → Cache Layer → Database on Miss

The application requests data through the cache interface rather than implementing the loading logic itself.

### 6.3 Write-Through Cache

Write-through caching updates the persistent database and cache as part of the same logical write workflow.

Workflow:

Application  
↓  
Write Request  
↓  
Persistent Database  
↓  
Update Cache  
↓  
Return Result

The implementations persist the database value before updating the cache.

**Advantages:**
- Newly written values can be immediately available in the cache.
- Reduces the likelihood of returning an older cached value after a successful write.

**Limitations:**
- Writes incur additional cache-update overhead.
- Independent database and cache systems do not automatically provide atomic transactions.
- Cache update failures require recovery or invalidation mechanisms.

### 6.4 Write-Behind Cache

Write-behind caching initially accepts a write into the cache or a durable queue and persists it to the database asynchronously.

Workflow:

Application  
↓  
Cache or Durable Queue  
↓  
Acknowledge Write  
↓  
Background Worker  
↓  
Persistent Database

**Advantages:**
- Can reduce synchronous database write pressure.
- Supports batching.
- Can improve write throughput.

**Limitations:**
- Data can be lost if the queue is not durable.
- Database persistence can lag behind cache updates.
- Retry handling and duplicate-event protection are necessary.
- Failure recovery becomes more complicated.

The Python implementation demonstrates process-local deferred writes. It is educational rather than production-durable. The PostgreSQL implementation models a transactional outbox for durable event recording.

## 7. Cache Invalidation

Cache invalidation removes or marks cached values as unusable when the underlying data changes.

It is one of the most important challenges in caching architecture.

For example:

A product price changes from ₹75,000 to ₹95,000.

If the database contains ₹95,000 while the cache still contains ₹75,000, the application may return incorrect pricing information.

### Invalidation Strategies

| Strategy | Mechanism | Trade-off |
|---|---|---|
| TTL expiration | Automatically expires entries | Temporary staleness |
| Explicit deletion | Removes a specific key | Requires correct invalidation |
| Namespace invalidation | Removes a group of keys | Can increase cache misses |
| Version-based invalidation | Compares source and cache versions | Requires version tracking |
| Event-driven invalidation | Publishes changes to cache consumers | Requires reliable event delivery |

### Version-Based Validation

Each persistent record can maintain a revision number.

The cache stores the revision used to generate its value.

A cache entry is valid only when:

`Cached Version = Database Version`

A mismatch indicates that the cached representation may be stale.

### Event-Driven Invalidation

An application can publish invalidation events after a successful database transaction.

Example:

Product Update  
↓  
PostgreSQL Transaction  
↓  
Commit  
↓  
Outbox Event  
↓  
Background Worker  
↓  
Redis Key Invalidation  
↓  
Other Application Instances Receive Updated State

The PostgreSQL implementation uses `cache_events` as an event outbox.

The event-processing query uses `FOR UPDATE SKIP LOCKED`, allowing multiple workers to process different pending events concurrently.

External cache invalidation must occur after the database transaction commits. A PostgreSQL transaction cannot automatically guarantee atomic changes in an independent Redis server.

## 8. Cache Stampede and Concurrent Requests

A cache stampede occurs when multiple requests simultaneously encounter an expired or missing cache entry and independently query the database.

Example:

- 100 requests request the same report.
- The report is absent from the cache.
- All 100 requests query PostgreSQL.
- Database load increases sharply.

### Prevention Mechanisms

**Per-Key Locking**

Only one request loads a particular missing key. Other requests wait for the result.

**Single-Flight Loading**

Concurrent requests share one in-progress asynchronous operation.

**TTL Jitter**

Randomly varies expiration times to reduce synchronized expiration.

**Stale-While-Revalidate**

Returns an older value temporarily while refreshing it in the background, when the application permits stale data.

**Prewarming**

Loads frequently accessed values before expected traffic increases.

The Python implementation uses per-key locks.

The JavaScript implementation uses an in-flight Promise registry.

The Java implementation uses `CompletableFuture` and a concurrent loading registry.

## 9. Multi-Level Caching

Multi-level caching combines local and distributed cache layers.

### L1: Application Cache

- Local to an application process.
- Very low access latency.
- Limited memory.
- Not automatically shared across instances.

### L2: Distributed Cache

- Shared across application instances.
- Introduces network latency.
- Supports centralized cache operations.
- Requires network and service availability.

### L3: Persistent Database

- Durable storage.
- Transactional capabilities.
- Higher access latency than memory caches.

### Request Workflow

Application Request  
↓  
L1 Application Cache  
├── Hit → Return  
└── Miss  
     ↓  
   L2 Redis Cache  
   ├── Hit → Populate L1 → Return  
   └── Miss  
        ↓  
      PostgreSQL  
        ↓  
      Populate L2  
        ↓  
      Populate L1  
        ↓  
      Return

The Python, C++17, and Java implementations demonstrate two-level caching using separate cache instances.

A production implementation must also address cross-instance invalidation. Updating Redis does not automatically remove an old entry from every application's local L1 cache.

Common solutions include:

- Pub/Sub invalidation messages.
- Version-based validation.
- Short L1 expiration times.
- Explicit invalidation events.
- Avoiding local caching for highly sensitive data.

## 10. Cache Consistency

Cache consistency describes how closely cached values reflect the latest persistent data.

### Strong Consistency

A read must reflect the latest successfully committed write according to the system's consistency guarantees.

This is difficult to guarantee across independent database and cache systems without additional coordination.

### Eventual Consistency

Cached values may temporarily differ from database values but converge after invalidation or refresh events are processed.

### Bounded Staleness

The architecture permits cached data to remain stale for a defined maximum period.

TTL can help bound the lifetime of cached data, provided expiration and refresh mechanisms operate correctly.

### Consistency Considerations

| Data Category | Typical Requirement |
|---|---|
| Product descriptions | Short-lived staleness may be acceptable |
| Product prices | Stronger freshness controls |
| User sessions | Strict expiration and security controls |
| Financial balances | Prefer authoritative database reads |
| Analytics reports | Eventual consistency may be acceptable |
| Application configuration | Version-based invalidation |

Caching policy must reflect the business consequences of stale information.

## 11. Redis Data Structures

Redis supports different data structures for different workloads.

| Data Structure | Application |
|---|---|
| String | Simple key/value caching |
| Hash | User profiles and structured records |
| List | Queues and ordered collections |
| Set | Unique identifiers and membership |
| Sorted Set | Rankings and leaderboards |
| Stream | Event processing and message workflows |

Selecting the correct data structure can reduce application complexity and unnecessary serialization.

### Redis Expiration

Redis supports expiration at the key level.

Expiration can be configured when writing a key or through a separate expiration command.

An expired key is treated as unavailable. Redis handles expiration through its internal expiration mechanisms.

### Redis Atomicity

Redis commands execute atomically at the command level.

For example, `INCR` performs an atomic counter increment.

This is preferable to a non-atomic application sequence that separately reads, increments, and writes a counter.

For multiple related operations, Redis transactions or Lua scripts can provide stronger operation-level coordination.

## 12. Cache Performance Metrics

A cache must be monitored to establish whether it actually improves application performance.

### Hit Rate

The hit rate measures the percentage of cache lookups successfully served from cache.

`Hit Rate = Cache Hits / (Cache Hits + Cache Misses)`

Example:

| Metric | Value |
|---|---:|
| Cache hits | 9,000 |
| Cache misses | 1,000 |
| Total requests | 10,000 |
| Hit rate | 90% |

A high hit rate does not automatically mean the caching architecture is effective. Cached data may be inexpensive to retrieve, or cache hits may still have high latency.

### Important Operational Metrics

| Metric | Meaning |
|---|---|
| Hit rate | Percentage of successful cache lookups |
| Miss rate | Percentage of unsuccessful cache lookups |
| Eviction count | Number of entries removed due to capacity |
| Expiration count | Number of expired entries |
| Cache latency | Time required for cache operations |
| Database query count | Number of database operations |
| Memory utilization | Cache memory consumption |
| Key cardinality | Number of distinct cache keys |
| Stale-read rate | Frequency of outdated cached values |
| Error rate | Failed cache operations |
| Connection count | Active cache connections |

The implementations maintain hit, miss, write, eviction, expiration, and invalidation metrics.

## 13. Security Considerations

Caching introduces security and data-isolation concerns.

### Sensitive Data

Avoid caching sensitive information unnecessarily.

Examples include:

- Passwords.
- Authentication secrets.
- Private access tokens.
- Payment credentials.
- Confidential personal information.

### Cache Key Isolation

Keys should include an appropriate namespace or tenant identifier when data belongs to different customers or organizations.

Example:

`tenant:101:product:500`

This reduces accidental cross-tenant data exposure.

### Authorization

A cache hit must not bypass authorization checks.

The application must validate whether the requesting user is permitted to access the cached resource.

### Cache Poisoning

Cache poisoning occurs when untrusted or incorrectly validated input causes malicious or incorrect data to be stored under a cache key.

Mitigations include:

- Validate input before caching.
- Use trusted cache population sources.
- Restrict writable cache namespaces.
- Avoid unsafe key construction.
- Apply access controls.
- Validate cached object versions.

### Redis Security

A production Redis deployment should use:

- Authentication.
- TLS where network security requires it.
- Network access restrictions.
- Least-privilege ACLs.
- Protected administrative operations.
- Appropriate memory limits.
- Monitoring and audit controls.

## 14. Failure Handling and Recovery

A caching architecture must remain operational when the cache becomes unavailable.

### Cache Failure

If Redis becomes unavailable, the application may temporarily fall back to PostgreSQL.

This is known as a cache bypass or fallback strategy.

The application must protect the database from sudden traffic increases during cache outages.

### Database Failure

If the database is unavailable but the cache remains available, some cached reads may continue to work.

The application must distinguish between:

- Cached data.
- Missing data.
- Expired data.
- Unavailable persistent storage.

It must not incorrectly interpret a database failure as a legitimate missing record.

### Write Failure

A failed persistent write must not be treated as a successful write-through operation.

The cache should not be updated with a value that the persistent database rejected.

### Retry Strategy

Use bounded retries with exponential backoff and jitter.

Repeated failures should not produce unlimited retry traffic.

### Write-Behind Recovery

A durable write-behind architecture requires:

- Persistent event storage.
- Retry counters.
- Idempotent consumers.
- Processing acknowledgements.
- Dead-letter handling.
- Monitoring of pending events.

The PostgreSQL outbox implementation provides the relational foundation for this workflow.

## 15. Implementation Mapping

The five source files approach caching from different engineering perspectives.

| Source File | Main Engineering Perspective | Implemented Mechanisms |
|---|---|---|
| Python | Repository and application workflow simulation | TTL, LRU, cache-aside, write-through, write-behind, concurrency |
| JavaScript | Event-driven asynchronous caching | Map, Promise coordination, EventEmitter, Redis-style operations |
| C++17 | Efficient cache data structures | Unordered map, linked list, mutex, TTL, LRU |
| Java 17 | Enterprise-oriented cache architecture | Interfaces, records, generics, CompletableFuture, metrics |
| PostgreSQL | Relational persistence and operational workflows | Cache tables, functions, procedures, triggers, outbox, reporting |

### Python Design

The Python implementation uses an `InMemoryCache` class as the main cache engine.

`CacheEntry` stores the value, creation time, expiration time, and version.

`CacheStats` maintains operational counters.

`CacheAsideService` coordinates database reads and cache population.

`WriteThroughService` persists data before populating the cache.

`WriteBehindService` demonstrates deferred persistence.

`MultiLayerCache` combines two cache instances.

The implementation uses monotonic time for TTL calculations, avoiding errors caused by system-clock adjustments.

### JavaScript Design

The JavaScript implementation emphasizes asynchronous application behavior.

`ApplicationCache` extends `EventEmitter` to publish cache lifecycle events.

`getOrLoad()` uses an in-flight Promise registry to coordinate concurrent requests.

`CacheAsideRepository` separates persistence and cache management.

`RedisStyleCache` demonstrates common Redis command semantics.

`structuredClone()` isolates stored values from accidental mutation through returned object references.

The implementation is suitable for a Node.js runtime and does not require third-party npm packages.

### C++17 Design

The C++ implementation focuses on memory-efficient data structures and synchronization.

`LRUCache` combines:

- `std::unordered_map` for average constant-time key lookup.
- `std::list` for maintaining recency order.
- `std::mutex` for synchronization.
- `std::optional` for representing cache misses.

The cache avoids using dynamically allocated external libraries.

The design uses `std::chrono::steady_clock` for expiration.

### Java 17 Design

The Java implementation uses enterprise-oriented domain modeling.

`Cache<K,V>` defines a generic cache contract.

`LruCache<K,V>` provides the concrete implementation.

`CacheEntry<V>` models stored data.

`Product` is an immutable record.

`CacheMetrics` uses `LongAdder` for concurrent statistics.

`CacheAsideService`, `ReadThroughService`, and `WriteThroughService` separate application access patterns.

`TwoLevelCache` models local and shared cache layers.

### PostgreSQL Design

The SQL implementation treats PostgreSQL as the durable source of truth.

Its relational model includes:

- Products.
- Cache configurations.
- Database cache entries.
- Application cache metadata.
- Redis-style cache registry.
- Cache events.
- Cache metrics.

Functions provide retrieval, writing, and invalidation.

A procedure performs expiration cleanup.

A trigger invalidates product-related cache entries when product records change.

The outbox table supports reliable propagation of invalidation events to external cache systems.

## 16. Algorithmic Complexity

The main in-memory LRU implementations use hash-based lookup and recency tracking.

| Operation | Expected Complexity |
|---|---|
| Cache lookup | O(1) average |
| Cache insertion | O(1) average |
| LRU recency update | O(1) |
| Cache deletion | O(1) average |
| LRU eviction | O(1) average |
| Full expiration cleanup | O(n) |
| Namespace invalidation | O(n) in the demonstrated implementations |

Here, `n` represents the number of cache entries.

The PostgreSQL implementation relies on indexes to accelerate namespace/key lookups and expiration queries.

Its actual query performance depends on table size, index selectivity, write volume, and database execution plans.

## 17. Testing and Validation Scenarios

The implementations demonstrate the following important cases:

| Scenario | Expected Behavior |
|---|---|
| Existing cache key | Return cached value |
| Missing cache key | Load from database |
| Expired key | Treat as cache miss |
| Capacity exceeded | Evict according to policy |
| Invalid key | Reject the request |
| Invalid TTL | Reject the operation |
| Database record updated | Invalidate or refresh cached value |
| Concurrent cache misses | Coordinate loading where implemented |
| Database read failure | Propagate loading failure |
| Missing database record | Return an explicit missing result |
| Namespace invalidation | Remove matching cache entries |
| Write-behind operation | Record deferred persistence work |

These cases cover functional correctness, concurrency, consistency, and failure handling.

## 18. Practical Limitations

The implementations are educational reference implementations rather than complete production cache services.

| Area | Limitation |
|---|---|
| Python | Process-local cache and non-durable write-behind queue |
| JavaScript | Map-based cache rather than a real Redis connection |
| C++17 | In-memory simulation without distributed synchronization |
| Java 17 | In-memory enterprise model without external persistence |
| PostgreSQL | Relational cache model rather than Redis protocol implementation |

A production distributed caching architecture must address:

- Distributed invalidation.
- Network failures.
- Cache persistence requirements.
- Memory limits.
- Data serialization.
- Cache key design.
- Authentication and authorization.
- Monitoring and alerting.
- High availability.
- Replication.
- Concurrent updates.
- Recovery after failures.

## 19. Database Cache vs Application Cache vs Redis

| Comparison | Database Cache | Application Cache | Redis |
|---|---|---|---|
| Storage | Database-managed storage | Process memory | Redis-managed memory |
| Sharing | Shared through database | Usually process-local | Shared across clients |
| Latency | Database query latency | Very low | Low network latency |
| Persistence | Database-dependent | Usually none | Optional |
| TTL | Application or database controlled | Application controlled | Native key expiration |
| Atomic counters | Database transactions | Requires synchronization | Native atomic commands |
| Distributed access | Yes | Not inherently | Yes |
| Complex queries | Supported by database | Not supported natively | Not its primary purpose |
| Typical use | Query results and durable metadata | Frequently reused local values | Sessions, shared state, counters, and fast lookups |

The choice depends on workload characteristics, consistency requirements, infrastructure constraints, and the cost of retrieving the original data.

## 20. Architectural Distinctions

The following concepts must remain separate:

- **Database caching:** Reduces repeated database operations by retaining reusable data.
- **Application caching:** Stores reusable data in application-process memory.
- **Redis:** Provides a shared in-memory data platform with native data structures and expiration mechanisms.
- **Cache-aside:** The application controls cache reads, misses, and population.
- **Read-through:** The cache layer handles loading missing values.
- **Write-through:** Persistent storage is updated before the cache is updated.
- **Write-behind:** Persistent writes are deferred through an asynchronous mechanism.
- **Eviction:** Removes entries to manage limited cache capacity.
- **Expiration:** Makes entries invalid after a defined period.
- **Invalidation:** Removes or marks cached data unusable after changes.
- **Cache consistency:** Defines how cached values relate to the authoritative data source.
- **Cache stampede:** Describes excessive concurrent loading after cache misses or expiration.

These mechanisms are related but solve different problems. A successful caching architecture combines appropriate access patterns, eviction policies, expiration rules, consistency controls, and failure-recovery mechanisms.
