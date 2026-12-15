# NoSQL Fundamentals: Why NoSQL Exists and Relational Limitations

## 1. Project Overview

This project explains the fundamental concepts behind NoSQL databases and demonstrates why alternative database architectures became important as application requirements evolved.

Traditional relational databases organize information into structured tables with predefined columns, relationships, constraints, and schemas.

Modern applications frequently process data that is heterogeneous, nested, rapidly changing, distributed, or generated at high velocity.

NoSQL databases provide alternative data models for addressing these requirements.

The project implements a document-oriented product storage system in five different technologies:

1. Python 3
2. JavaScript (Node.js)
3. C++17
4. Java 17
5. PostgreSQL with JSONB

All implementations solve the same underlying problem.

## 2. Problem Statement

Consider an e-commerce application managing multiple product categories.

Different products have different properties.

For example, a laptop requires:

- Processor
- RAM
- Storage

A smartphone requires:

- Camera resolution
- Battery capacity
- Screen size

An office chair requires:

- Material
- Adjustable functionality
- Weight capacity

A traditional relational database might require a common products table containing all possible attributes.

This approach can introduce numerous nullable columns.

Alternatively, the application can create separate tables for different product categories. This introduces additional relationships, queries, and schema-management requirements.

A document-oriented database stores each product with its relevant attributes.

This provides greater flexibility when product structures differ.

## 3. Why NoSQL Exists

NoSQL databases emerged to address data-management requirements that are difficult or expensive to satisfy using conventional relational database designs in certain workloads.

Important motivations include:

### Flexible data structures

Applications may receive records with different attributes.

Document databases can store these records without requiring every document to have identical fields.

### Rapid application development

Frequently changing requirements can make repeated relational schema migrations expensive.

Flexible document structures can reduce the need for structural changes when introducing new attributes.

### Horizontal scalability

Some NoSQL systems support distributing data across multiple servers.

This allows applications to increase storage and processing capacity by adding machines.

Horizontal scaling is not exclusive to NoSQL. Modern relational databases also support distributed architectures and partitioning.

### High-volume data processing

Applications handling large numbers of events, user activities, telemetry records, and transactions may benefit from specialized database architectures.

### Nested and hierarchical information

Document databases can represent nested objects and arrays directly.

This can reduce the need to reconstruct application objects using multiple JOIN operations.

### Distributed application architectures

Globally distributed applications may require data replication, geographically distributed access, and availability-oriented architectures.

Some NoSQL systems provide features designed for these requirements.

## 4. Limitations of Relational Databases

Relational databases remain extremely useful, but certain requirements can introduce challenges.

### Fixed schema requirements

Traditional relational tables define columns and data types before records are inserted.

Changing a table structure may require migrations.

### Sparse attributes

When different records have different properties, a shared table can contain many NULL values.

### Complex relationships

Highly nested information can require multiple related tables and JOIN operations.

### Schema evolution

Applications with rapidly changing data structures may require frequent database modifications.

### Distributed scaling complexity

Scaling traditional relational architectures across multiple machines can require additional planning involving replication, partitioning, sharding, and consistency.

These limitations are workload-dependent. They do not mean relational databases cannot scale or handle flexible data.

## 5. Understanding NoSQL Data Models

NoSQL is a broad category rather than a single database architecture.

Four important models are:

### Document databases

Store records as documents, commonly using JSON-like structures.

Examples:

- MongoDB
- Couchbase
- Amazon DocumentDB

Typical applications include product catalogs, content management, and user profiles.

### Key-value databases

Store information using unique keys associated with values.

Examples:

- Redis
- Amazon DynamoDB

Typical applications include caching, session management, and fast lookups.

### Wide-column databases

Organize information into column families and support distributed data storage.

Examples:

- Apache Cassandra
- Apache HBase

Typical applications include event processing, telemetry, and large-scale distributed workloads.

### Graph databases

Represent information using nodes, relationships, and properties.

Examples:

- Neo4j
- Amazon Neptune

Typical applications include fraud detection, recommendation engines, and social networks.

## 6. Implementation Architecture

The project uses a document-oriented product storage model.

Each product contains:

- Unique document ID
- Product name
- Category
- Price
- Flexible attributes

Example document:

    {
        "id": "P001",
        "name": "Laptop",
        "category": "Electronics",
        "price": 75000,
        "attributes": {
            "processor": "Intel i7",
            "ram_gb": 16,
            "storage_gb": 512
        }
    }

Another document can have completely different attributes.

    {
        "id": "P002",
        "name": "Smartphone",
        "category": "Electronics",
        "price": 35000,
        "attributes": {
            "camera_mp": 50,
            "battery_mah": 5000,
            "screen_inches": 6.5
        }
    }

Both documents belong to the same collection conceptually, but they do not require identical attribute structures.

### Common operations

Every implementation supports:

1. Document insertion.
2. Document validation.
3. Duplicate ID prevention.
4. Category-based searches.
5. Attribute-based searches.
6. Document deletion.
7. Document counting.
8. Error handling.

The implementations use in-memory storage except for PostgreSQL, which persists documents in a database table.

## 7. Execution Instructions

### Python 3

Requirements:

- Python 3.9 or later.
- No external packages required.

Save the Python implementation as:

    nosql_fundamentals.py

Execute:

    python nosql_fundamentals.py

### JavaScript

Requirements:

- Node.js 18 or later.

Save the JavaScript implementation as:

    nosql_fundamentals.js

Execute:

    node nosql_fundamentals.js

### C++17

Requirements:

- GCC, Clang, or another C++17-compatible compiler.

Save the implementation as:

    nosql_fundamentals.cpp

Compile:

    g++ -std=c++17 -O2 -Wall -Wextra -pedantic nosql_fundamentals.cpp -o nosql_fundamentals

Execute:

    ./nosql_fundamentals

On Windows:

    nosql_fundamentals.exe

### Java 17

Requirements:

- JDK 17 or later.

Save the implementation as:

    NoSQLFundamentals.java

Compile:

    javac NoSQLFundamentals.java

Execute:

    java NoSQLFundamentals

### PostgreSQL

Requirements:

- PostgreSQL 14 or later.
- A database user with permission to create tables, indexes, and execute SQL statements.

Create a database:

    CREATE DATABASE nosql_learning;

Connect:

    psql -U postgres -d nosql_learning

Save the SQL implementation as:

    nosql_fundamentals.sql

Execute:

    psql -U postgres -d nosql_learning -f nosql_fundamentals.sql

The PostgreSQL implementation uses JSONB to represent flexible document structures.

## 8. Validation and Security

The implementations include validation and basic defensive programming.

### Document identity

Every document requires a unique, non-empty identifier.

Duplicate identifiers are rejected.

### Required fields

Product names and categories must contain valid text.

### Attribute validation

Attribute collections must have the expected structure.

Unsupported values and invalid numeric values are rejected where applicable.

### Price validation

Negative prices and non-finite numeric values are rejected.

### Document size

The Python and JavaScript implementations limit serialized document size to 1 MB.

### Query validation

Search operations validate their input parameters before accessing records.

### SQL constraints

The PostgreSQL implementation uses:

- Primary keys
- NOT NULL constraints
- CHECK constraints
- JSONB type validation
- Database indexes

### Security considerations

A production implementation should also consider:

- Authentication and authorization.
- Encryption in transit and at rest.
- Input-size limits.
- Access control at document and collection levels.
- Safe query construction.
- Audit logging.
- Backup and recovery.
- Data retention policies.
- Protection against malicious or oversized JSON documents.

The demonstration does not implement network authentication or production database authorization.

## 9. Performance Considerations

The implementations use different internal storage structures.

| Technology | Storage structure | Typical lookup |
|---|---|---|
| Python | Dictionary | Hash-based |
| JavaScript | Map | Hash-based |
| C++ | std::map | Tree-based |
| Java | HashMap | Hash-based |
| PostgreSQL | Table with JSONB | Index-dependent |

### In-memory implementations

Python dictionaries, JavaScript Maps, and Java HashMaps provide expected O(1) lookup by document ID under normal hash distribution.

C++ std::map provides O(log n) lookup.

Category and attribute searches scan the documents.

Their time complexity is O(n) for n documents, excluding the cost of comparing individual attribute values.

### PostgreSQL implementation

The PostgreSQL implementation uses:

- B-tree indexing for category searches.
- GIN indexing for JSONB attribute searches.
- Primary-key indexing for document identity.

Indexes improve suitable queries but consume storage and increase write overhead.

Actual performance depends on table size, query selectivity, data distribution, and query planning.

## 10. Complexity Analysis

Let:

- n = number of stored documents.
- a = average number of attributes per document.

| Operation | Python | JavaScript | C++ | Java |
|---|---|---|---|---|
| Insert | Expected O(1) | Expected O(1) | O(log n) | Expected O(1) |
| Search by ID | Expected O(1) | Expected O(1) | O(log n) | Expected O(1) |
| Search by category | O(n) | O(n) | O(n) | O(n) |
| Search by attribute | O(n) | O(n) | O(n) | O(n) |
| Delete by ID | Expected O(1) | Expected O(1) | O(log n) | Expected O(1) |

Attribute searches may require additional work proportional to the number of attributes examined.

PostgreSQL indexed queries have different performance characteristics and should be evaluated using EXPLAIN ANALYZE.

## 11. Relational vs NoSQL Comparison

| Feature | Relational databases | NoSQL databases |
|---|---|---|
| Data organization | Tables | Multiple data models |
| Schema | Usually predefined | Model-dependent |
| Relationships | Native relational support | Model-dependent |
| JOIN operations | Strong support | Varies by database |
| Nested documents | Supported through types such as JSONB | Native in document databases |
| Transactions | Strong support | Varies by implementation |
| Scaling | Vertical and distributed options | Often designed for horizontal distribution |
| Data consistency | Configurable ACID guarantees | Depends on database and configuration |
| Best application | Structured relational workloads | Workloads suited to specialized data models |

Neither approach is universally superior.

The correct choice depends on application requirements, consistency, query patterns, operational complexity, scalability, and data relationships.

## 12. PostgreSQL JSONB: Important Technical Consideration

The PostgreSQL implementation demonstrates an important distinction.

PostgreSQL is a relational database management system.

Its JSONB data type supports flexible, nested document-like data inside relational tables.

This means an application can combine:

- Relational tables.
- Primary and foreign keys.
- SQL transactions.
- Structured columns.
- Flexible JSONB documents.
- GIN indexes.

JSONB provides document-oriented capabilities, but it does not transform PostgreSQL into a dedicated NoSQL database.

This is an example of a hybrid relational and document-storage approach.

## 13. Expected Output

The applications demonstrate:

- Three heterogeneous product documents.
- Successful document insertion.
- Document listing.
- Category-based retrieval.
- Attribute-based retrieval.
- Duplicate ID rejection.
- Invalid document rejection.
- Successful document deletion.
- Updated document counts.

The PostgreSQL implementation additionally demonstrates JSONB queries and database-level constraints.

## 14. Learning Outcomes

After completing this project, learners should understand:

1. Why NoSQL databases emerged.
2. How relational schemas organize data.
3. Why heterogeneous records can create relational modeling challenges.
4. How document databases represent nested information.
5. The differences between document, key-value, wide-column, and graph databases.
6. How JSONB provides flexible data storage in PostgreSQL.
7. How indexes improve database query performance.
8. Why NoSQL does not automatically guarantee better scalability or performance.
9. How consistency, availability, and distributed architecture influence database selection.
10. How to implement basic document storage in multiple programming languages.

## 15. Conclusion

NoSQL databases address important requirements associated with flexible data structures, distributed systems, changing application requirements, and specialized access patterns.

Relational databases remain essential when structured relationships, constraints, complex SQL queries, and transactional guarantees are central to an application.

Modern database engineering frequently combines relational and non-relational approaches.

Understanding both models enables developers and architects to select appropriate storage technologies based on actual workload requirements rather than assuming that one database category is always better.
