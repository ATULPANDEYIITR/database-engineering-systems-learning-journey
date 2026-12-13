# Infrastructure Capacity Planning

## 1. Project Overview

Infrastructure Capacity Planning is a multi-language implementation for estimating future infrastructure requirements.

It calculates the capacity needed for four infrastructure resources:

1. CPU (vCPU)
2. Memory (GB)
3. Storage (TB)
4. IOPS (Input/Output Operations Per Second)

The calculator considers:

- Current infrastructure capacity.
- Annual compound growth.
- Planning horizon in years.
- Target resource utilization.
- Additional operational headroom.

The objective is to estimate infrastructure requirements before existing resources become insufficient.

## 2. Problem Statement

Infrastructure environments experience increasing workloads over time.

Without systematic capacity planning, organizations may encounter:

- CPU resource exhaustion.
- Memory pressure.
- Storage shortages.
- Disk performance bottlenecks.
- Increased application latency.
- Infrastructure overprovisioning.
- Unexpected infrastructure expenditure.
- Reduced service availability.

This project implements a consistent forecasting model to estimate future demand and the infrastructure capacity required to support that demand.

## 3. Mathematical Approach

### 3.1 Compound Growth

Future demand is calculated using compound annual growth.

Formula:

Future Demand = Current Capacity × (1 + Growth Rate)^Years

Where:

- Current Capacity = Existing infrastructure resource.
- Growth Rate = Expected annual growth as a decimal.
- Years = Planning horizon.

Example:

Current CPU = 16 vCPU

Annual growth = 25%

Planning horizon = 3 years

Future demand:

16 × (1.25)^3 = 31.25 vCPU

### 3.2 Utilization Adjustment

Infrastructure should not necessarily operate at 100% utilization.

A utilization target provides operating capacity for workload fluctuations.

Formula:

Utilization Adjusted Capacity = Future Demand / Target Utilization

For example:

Future demand = 31.25 vCPU

Target utilization = 70%

Utilization adjusted capacity:

31.25 / 0.70 = 44.64 vCPU

### 3.3 Operational Headroom

Additional headroom provides capacity for unexpected demand and operational fluctuations.

Formula:

Required Capacity = Future Demand × (1 + Headroom) / Target Utilization

Using 20% headroom:

Required Capacity = 31.25 × 1.20 / 0.70

Required Capacity = 53.57 vCPU

Final provisioned capacity:

54 vCPU

All final capacity values are rounded upward to whole units.

## 4. Input Parameters

| Parameter | Description | Default |
|---|---|---:|
| CPU | Current CPU capacity in vCPU | 16 |
| Memory | Current memory in GB | 64 |
| Storage | Current storage in TB | 10 |
| IOPS | Current storage performance capacity | 12,000 |
| Growth | Annual growth rate | 25% |
| Years | Planning horizon | 3 |
| Utilization | Maximum planned utilization | 70% |
| Headroom | Additional capacity reserve | 20% |

Growth and headroom must be provided as decimal fractions when using command-line arguments.

Examples:

- 25% growth = 0.25
- 20% headroom = 0.20
- 70% utilization = 0.70

## 5. Implementation Architecture

The project contains six independent implementations.

| Implementation | Technology | Execution |
|---|---|---|
| Python | Python 3 | Interpreter |
| JavaScript | Node.js | Runtime |
| C++ | C++17 | Native compilation |
| Java | Java 17 | JVM |
| PostgreSQL | PostgreSQL SQL | Database function |
| Documentation | Markdown | README |

Each implementation independently performs the same mathematical calculations.

### Python

Uses:

- argparse for command-line arguments.
- Dictionaries for resource organization.
- Math functions for compound growth and rounding.
- JSON for structured output.
- Exception handling for invalid inputs.

### JavaScript

Uses:

- Node.js command-line arguments.
- Number validation.
- Object-based resource management.
- Math.pow() for growth calculations.
- JSON output.

### C++17

Uses:

- Structures for input and result management.
- Long double for numerical calculations.
- Standard library mathematical functions.
- Vector-based resource management.
- Exception handling.

### Java 17

Uses:

- Records for structured data.
- LinkedHashMap for deterministic output.
- Strongly typed input validation.
- Math.pow() and Math.ceil().
- Java exception handling.

### PostgreSQL

Uses:

- A dedicated capacity_planning schema.
- A reusable PL/pgSQL function.
- NUMERIC data types.
- Database-side input validation.
- Tabular output through RETURNS TABLE.

## 6. Execution Instructions

### 6.1 Python

Save the implementation as:

capacity_planner.py

Run with default values:

    python capacity_planner.py

Run with custom values:

    python capacity_planner.py 32 128 25 25000 0.30 5 0.65 0.25

Arguments:

    CPU MEMORY_GB STORAGE_TB IOPS GROWTH YEARS UTILIZATION HEADROOM

### 6.2 JavaScript

Save the implementation as:

capacity_planner.js

Run:

    node capacity_planner.js

Custom execution:

    node capacity_planner.js 32 128 25 25000 0.30 5 0.65 0.25

Requires Node.js 18 or later.

### 6.3 C++17

Save the implementation as:

capacity_planner.cpp

Compile:

    g++ -std=c++17 -O2 -Wall -Wextra -pedantic capacity_planner.cpp -o capacity_planner

Execute:

    ./capacity_planner

Custom execution:

    ./capacity_planner 32 128 25 25000 0.30 5 0.65 0.25

On Windows PowerShell:

    g++ -std=c++17 -O2 -Wall -Wextra -pedantic capacity_planner.cpp -o capacity_planner.exe

    .\capacity_planner.exe

### 6.4 Java 17

Save the implementation as:

CapacityPlanner.java

Compile:

    javac CapacityPlanner.java

Execute:

    java CapacityPlanner

Custom execution:

    java CapacityPlanner 32 128 25 25000 0.30 5 0.65 0.25

### 6.5 PostgreSQL

Save the implementation as:

capacity_planner.sql

Execute using psql:

    psql -U postgres -d your_database -f capacity_planner.sql

The script creates:

    capacity_planning

And the reusable function:

    capacity_planning.calculate_capacity()

Example:

    SELECT *
    FROM capacity_planning.calculate_capacity(
        32,
        128,
        25,
        25000,
        0.30,
        5,
        0.65,
        0.25
    );

The SQL implementation is compatible with PostgreSQL 14 and later.

## 7. Expected Output

Using the default input values:

| Resource | Current | Projected Demand | Required Capacity |
|---|---:|---:|---:|
| CPU (vCPU) | 16 | 31.25 | 54 |
| Memory (GB) | 64 | 125.00 | 215 |
| Storage (TB) | 10 | 19.53 | 34 |
| IOPS | 12,000 | 23,437.50 | 40,179 |

Planning assumptions:

- Annual growth: 25%
- Planning horizon: 3 years
- Target utilization: 70%
- Additional headroom: 20%

Small differences in displayed floating-point values may occur across programming languages.

## 8. Input Validation and Error Handling

All implementations enforce the following validation rules.

| Validation | Accepted Range |
|---|---|
| CPU | Greater than 0 |
| Memory | Greater than 0 |
| Storage | Greater than 0 |
| IOPS | Greater than 0 |
| Annual growth | 0 to 500% |
| Planning horizon | 0 to 30 years |
| Target utilization | Greater than 0 and at most 100% |
| Headroom | 0 to 200% |

Additional checks include:

- Exactly eight command-line arguments when custom inputs are supplied.
- Numeric input validation.
- Rejection of non-finite values.
- Integer validation for planning years.
- Overflow detection.
- Upward rounding of required capacity.
- Explicit error messages.

## 9. Complexity Analysis

Let:

- N = Number of infrastructure resources.
- Y = Number of planning years.

The implementation evaluates four independent infrastructure resources.

| Operation | Time Complexity |
|---|---|
| Input validation | O(1) |
| Growth calculation | O(1) using exponentiation |
| Resource projection | O(N) |
| Required capacity calculation | O(N) |
| Result generation | O(N) |

Overall time complexity:

O(N)

Since the number of infrastructure resources is fixed at four, execution time is effectively constant.

Space complexity:

O(N)

The implementations maintain a fixed-size collection of resource inputs and results.

## 10. Performance and Technical Considerations

### CPU Planning

CPU requirements should be evaluated using:

- Average CPU utilization.
- Peak CPU utilization.
- CPU throttling.
- Concurrent workload demand.
- Processing-intensive workloads.

### Memory Planning

Memory capacity should account for:

- Application working sets.
- Database buffer pools.
- Operating system requirements.
- Memory leaks.
- Container memory limits.
- Peak concurrent workloads.

### Storage Planning

Storage requirements should consider:

- Existing data volume.
- Annual data accumulation.
- Database growth.
- Backup retention.
- Replication requirements.
- Storage redundancy.
- Snapshot retention.
- Temporary working space.

### IOPS Planning

IOPS should be evaluated alongside:

- Read operations.
- Write operations.
- Random versus sequential access.
- Block size.
- Read/write ratios.
- Storage latency.
- Peak concurrent operations.
- Storage throughput.

IOPS and throughput are related but are not interchangeable.

### Capacity and Infrastructure Constraints

The calculated capacity represents a planning estimate, not a guaranteed hardware configuration.

Actual provisioning should account for:

- Cloud instance families.
- Available CPU and memory combinations.
- Storage performance limits.
- Hypervisor overhead.
- Container orchestration overhead.
- Hardware redundancy.
- Availability zones.
- Service-level agreements.

## 11. Security and Reliability

The project incorporates basic software security and reliability practices:

1. Strict input validation.
2. Rejection of invalid numeric values.
3. Protection against unreasonable planning horizons.
4. Overflow detection.
5. No external network dependencies.
6. No shell command execution from user input.
7. Parameterized PostgreSQL function inputs.
8. Deterministic resource calculations.
9. Explicit failure reporting.

For production database deployment, restrict execution permissions to authorized users and roles.

## 12. Testing Strategy

Recommended test scenarios:

| Test | Growth | Years | Expected Behavior |
|---|---:|---:|---|
| Baseline | 25% | 3 | Normal forecast |
| No growth | 0% | 5 | Demand remains unchanged |
| No planning period | 25% | 0 | Current demand is projected |
| High growth | 100% | 5 | Exponential capacity increase |
| Zero utilization | N/A | N/A | Reject input |
| Negative CPU | N/A | N/A | Reject input |
| Negative headroom | N/A | N/A | Reject input |
| Excessive planning period | N/A | 31 | Reject input |
| Invalid numeric input | N/A | N/A | Reject input |

A cross-language test should use identical inputs and compare the four calculated capacity values.

## 13. Limitations

This implementation uses a constant annual growth assumption.

Real infrastructure demand may vary due to:

- Seasonal workloads.
- Business expansion.
- Application releases.
- Database migrations.
- Unexpected traffic spikes.
- Data retention policy changes.
- Hardware performance changes.

The model does not automatically discover existing infrastructure or measure actual utilization.

It also does not calculate infrastructure costs or select cloud instance types.

Storage is treated as a single capacity metric. Backup and replica storage must be included in the baseline or modeled separately.

## 14. Potential Extensions

The architecture can be extended with:

1. Historical utilization ingestion.
2. Monthly and quarterly capacity forecasts.
3. Multiple workload growth scenarios.
4. CPU and memory peak utilization analysis.
5. Storage IOPS and throughput forecasting.
6. Cloud infrastructure cost estimation.
7. Kubernetes node capacity planning.
8. Database storage forecasting.
9. Capacity threshold alerts.
10. Infrastructure monitoring integration.
11. Monte Carlo demand simulations.
12. Automated infrastructure recommendations.

## 15. Final Objective

This project provides a reproducible, multi-language foundation for infrastructure capacity planning.

It demonstrates compound growth forecasting, utilization-based provisioning, operational headroom, numerical validation, database implementation, and cross-language consistency.

The resulting capacity estimates can support infrastructure budgeting, cloud resource planning, system architecture reviews, and operational scalability decisions.
