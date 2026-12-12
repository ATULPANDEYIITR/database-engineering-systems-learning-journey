# Load Testing: Throughput, Latency and Concurrency

## 1. Project Overview

This project implements a concurrent load-testing simulator in five technologies:

1. Python 3
2. JavaScript (Node.js)
3. C++17
4. Java 17
5. PostgreSQL

The objective is to understand and measure three important performance metrics:

- Throughput: Number of completed requests per second.
- Latency: Time taken to complete an individual request.
- Concurrency: Number of requests being processed simultaneously.

Each implementation independently simulates concurrent requests with a configurable service time and test duration.

The implementations produce comparable performance metrics, although their actual execution times and request counts will differ because of runtime scheduling and language-specific overhead.

**Important:** These programs simulate request processing using sleep operations. They do not generate actual HTTP traffic or measure a real web server.

## 2. Problem Statement

A system must be evaluated under concurrent workloads to understand its performance characteristics.

The load-testing simulator must:

- Accept a configurable test duration.
- Accept a configurable number of concurrent workers.
- Simulate a configurable request-processing time.
- Execute requests concurrently.
- Record individual request latencies.
- Calculate total completed requests.
- Calculate throughput.
- Calculate average, minimum and maximum latency.
- Calculate P50, P95 and P99 latency.
- Track maximum observed concurrency.
- Validate configuration and handle execution errors.

## 3. Configuration

All implementations use the same default configuration.

| Parameter | Default | Validation |
|---|---:|---|
| Duration | 5 seconds | Greater than 0, maximum 3600 |
| Concurrency | 10 workers | 1 to 1000 |
| Service time | 10 ms | 1 to 60000 ms |

The configuration can be modified through command-line arguments in Python, JavaScript, C++ and Java.

The PostgreSQL implementation uses variables declared inside its DO block.

## 4. Performance Metrics

### 4.1 Throughput

Throughput measures the number of successfully completed simulated requests per second.

Formula:

    Throughput = Completed Requests / Actual Test Duration

Example:

    Completed requests = 1000
    Actual duration = 5 seconds

    Throughput = 1000 / 5
    Throughput = 200 requests/second

Higher throughput generally indicates greater processing capacity, provided that latency and error rates remain acceptable.

### 4.2 Latency

Latency measures the elapsed time between starting and completing a simulated request.

The project measures:

- Minimum latency
- Maximum latency
- Average latency
- P50 latency
- P95 latency
- P99 latency

Percentile interpretation:

| Metric | Meaning |
|---|---|
| P50 | 50% of requests completed within this time |
| P95 | 95% of requests completed within this time |
| P99 | 99% of requests completed within this time |

P95 and P99 are particularly useful for identifying slow requests that average latency may conceal.

### 4.3 Concurrency

Concurrency represents the number of requests being processed at the same time.

For example:

    Concurrent workers = 10

    Worker 1  -> Request processing
    Worker 2  -> Request processing
    Worker 3  -> Request processing
    ...
    Worker 10 -> Request processing

The maximum observed active request count is recorded during execution.

## 5. Implementation Details

### Python

Technology:
- threading
- time.perf_counter()
- threading.Lock
- statistics
- argparse

Implementation approach:

1. Create a fixed number of worker threads.
2. Establish a common test deadline.
3. Execute simulated requests concurrently.
4. Record each request's latency.
5. Synchronize shared measurements using a lock.
6. Calculate throughput and latency percentiles.
7. Display the performance report.

The monotonic performance counter is used for reliable elapsed-time measurements.

### JavaScript

Technology:
- Node.js
- Promise
- async/await
- setTimeout
- performance.now()

Implementation approach:

1. Create concurrent asynchronous workers.
2. Establish a shared deadline.
3. Simulate request processing asynchronously.
4. Record request completion times.
5. Track active workers.
6. Calculate latency percentiles.
7. Generate the final report.

The implementation uses asynchronous operations rather than creating operating-system threads.

### C++17

Technology:
- std::thread
- std::atomic
- std::mutex
- std::chrono
- std::vector

Implementation approach:

1. Create native worker threads.
2. Use atomic counters for concurrent measurements.
3. Synchronize latency collection using a mutex.
4. Use steady_clock for monotonic timing.
5. Sort latency observations.
6. Calculate statistical metrics.
7. Display the report.

Atomic variables reduce unnecessary locking for counters.

### Java 17

Technology:
- ExecutorService
- Callable
- Future
- AtomicInteger
- AtomicLong
- Collections
- System.nanoTime()

Implementation approach:

1. Create a fixed-size thread pool.
2. Submit concurrent worker tasks.
3. Execute simulated requests.
4. Collect latency observations.
5. Track concurrent activity using atomic counters.
6. Retrieve worker results.
7. Calculate performance metrics.
8. Shut down the executor safely.

The fixed-size executor prevents uncontrolled thread creation.

### PostgreSQL

Technology:
- PL/pgSQL
- DO block
- Temporary tables
- generate_series()
- PERCENTILE_CONT()
- Aggregate functions

Implementation approach:

1. Define load-test configuration.
2. Validate input parameters.
3. Generate synthetic request observations.
4. Assign observations to virtual users.
5. Calculate latency statistics.
6. Calculate throughput.
7. Store structured results in a temporary report table.
8. Return the results using SQL.

The PostgreSQL implementation generates synthetic observations mathematically. It does not execute simultaneous database sessions or perform real concurrent transactions.

## 6. Project Structure

Save the implementations using the following filenames:

    load_testing/
    |
    |-- load_test.py
    |-- load_test.js
    |-- load_test.cpp
    |-- LoadTesting.java
    |-- load_test.sql
    |-- README.md

## 7. Execution Instructions

### 7.1 Python

Requirements:

- Python 3.9 or later
- No third-party packages required

Run:

    python load_test.py

Custom configuration:

    python load_test.py --duration 10 --concurrency 50 --service-ms 20

### 7.2 JavaScript

Requirements:

- Node.js 18 or later

Run:

    node load_test.js

Custom configuration:

    node load_test.js --duration 10 --concurrency 50 --service-ms 20

### 7.3 C++17

Requirements:

- C++17-compatible compiler
- GCC, Clang or MSVC

Compile with GCC:

    g++ -std=c++17 -O2 -pthread load_test.cpp -o load_test

Execute:

    ./load_test

Custom configuration:

    ./load_test --duration 10 --concurrency 50 --service-ms 20

Windows execution:

    g++ -std=c++17 -O2 -pthread load_test.cpp -o load_test.exe

    .\load_test.exe --duration 10 --concurrency 50 --service-ms 20

### 7.4 Java 17

Requirements:

- JDK 17 or later

Compile:

    javac LoadTesting.java

Execute:

    java LoadTesting

Custom configuration:

    java LoadTesting --duration 10 --concurrency 50 --service-ms 20

### 7.5 PostgreSQL

Requirements:

- PostgreSQL 15 or later
- psql command-line client

Execute:

    psql -U postgres -d postgres -f load_test.sql

The script uses temporary tables, which are automatically removed when the transaction completes.

## 8. Example Output

A typical report contains:

    ========== LOAD TEST REPORT ==========

    Actual duration       : 5.010 seconds
    Completed requests    : 4900
    Throughput            : 978.04 requests/sec
    Average latency       : 10.150 ms
    Minimum latency       : 10.010 ms
    Maximum latency       : 11.200 ms
    P50 latency           : 10.100 ms
    P95 latency           : 10.800 ms
    P99 latency           : 11.000 ms
    Maximum concurrency   : 10

    ======================================

These figures are illustrative. Actual output depends on execution conditions.

## 9. Validation and Error Handling

The implementations validate:

- Positive test duration.
- Maximum allowed test duration.
- Positive concurrency.
- Maximum worker count.
- Positive service time.
- Maximum service time.
- Numeric command-line arguments.
- Missing command-line values.
- Unsupported command-line options.

Execution safeguards include:

- Bounded worker counts.
- Monotonic clocks.
- Thread-safe shared measurements.
- Controlled thread-pool execution.
- Exception handling.
- Empty-result detection.
- Database statement and lock timeouts.

The simulator does not execute arbitrary user-supplied commands or network requests.

## 10. Complexity Analysis

Let:

- N = Total completed simulated requests.
- C = Number of concurrent workers.
- S = Average time required to simulate one request.

| Operation | Time Complexity |
|---|---|
| Request execution | O(N) |
| Latency recording | O(N) |
| Sorting latencies | O(N log N) |
| Percentile calculation after sorting | O(1) |
| Average calculation | O(N) |
| Report generation | O(1) |

Overall time complexity:

    O(N log N)

Space complexity:

    O(N)

The latency samples are stored in memory to calculate exact percentiles.

For very large load tests, a production implementation should consider streaming histograms or approximate quantile algorithms to reduce memory consumption.

## 11. Technical Considerations

### 11.1 Throughput and Latency Relationship

Throughput and latency are related but measure different aspects of performance.

A system may achieve high throughput while experiencing poor tail latency.

For this reason, throughput should always be evaluated alongside P95 and P99 latency.

### 11.2 Concurrency and Resource Utilization

Increasing concurrency can improve throughput until system resources become constrained.

Potential bottlenecks include:

- CPU utilization
- Memory consumption
- Thread scheduling
- Database connections
- Network bandwidth
- Disk I/O
- Application locks
- Connection pool limits

Increasing concurrency indefinitely does not guarantee better performance.

### 11.3 Simulation Limitations

This implementation is an educational load-testing simulator.

Its measurements include runtime scheduling and timer overhead.

It does not measure:

- HTTP request and response times.
- Real network latency.
- TLS handshake performance.
- Database query performance.
- Server-side resource consumption.
- Actual application error rates.
- Distributed system bottlenecks.

For real application benchmarking, use an HTTP load-testing framework such as k6, Apache JMeter, Locust or Gatling.

### 11.4 Reproducibility

For meaningful comparisons:

1. Keep the workload configuration consistent.
2. Use the same machine and runtime environment.
3. Run multiple independent tests.
4. Record system resource utilization.
5. Compare P95 and P99 latency.
6. Avoid comparing measurements from heavily loaded environments.
7. Separate warm-up runs from measured runs.

### 11.5 Interpreting Results

A practical performance assessment should consider:

| Observation | Possible Interpretation |
|---|---|
| High throughput, low latency | Efficient request processing |
| High throughput, high P99 | Potential tail-latency problem |
| Low throughput, low concurrency | Worker or workload limitation |
| Increasing latency with concurrency | Resource contention |
| Throughput stops increasing | Possible saturation |
| Large difference between average and P99 | Uneven request performance |

## 12. Learning Outcomes

After implementing this project, the developer should understand:

1. Fundamentals of load testing.
2. Throughput measurement.
3. Request latency measurement.
4. Concurrent worker execution.
5. Thread synchronization.
6. Asynchronous programming.
7. Atomic operations.
8. Thread-pool management.
9. SQL-based performance analysis.
10. Percentile calculations.
11. Performance bottleneck identification.
12. Benchmarking methodology.

## 13. Future Extensions

Potential improvements include:

- Real HTTP load generation.
- GET and POST request support.
- Configurable request payloads.
- HTTP status-code tracking.
- Failed request analysis.
- Connection timeout handling.
- Response-size measurements.
- Ramp-up and ramp-down testing.
- Constant-arrival-rate workloads.
- Multiple target endpoints.
- CSV and JSON report exports.
- Real-time throughput monitoring.
- CPU and memory monitoring.
- Distributed load generation.
- Historical benchmark comparisons.
- Performance regression detection.
- Automated threshold validation.

## 14. Conclusion

This project provides five independent implementations of a concurrent load-testing simulator.

Each implementation demonstrates how to execute bounded concurrent workloads, measure request latency, calculate throughput and report concurrency.

Together, these implementations provide a practical foundation for understanding performance testing across Python, JavaScript, C++17, Java 17 and PostgreSQL.
