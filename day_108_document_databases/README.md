# Day 108: Document Databases - document databases

## Learning objective

Model flexible JSON-like documents, validate shared fields, query nested attributes and perform safe partial updates.

## Scenario and core concepts

Scenario: an e-commerce catalogue stores laptops, phones and furniture with different category-specific attributes. Concepts: document/collection/identifier, nested objects, flexible-but-validated schema, nested predicates, partial updates, schema versions, embedding versus references.

## Practical workflow

1. Build the smallest representative data model.
2. Run the example and inspect how the chosen access pattern or algorithm behaves.
3. Change an input and verify the outcome.
4. Review the trade-offs, limits and failure modes described below.

## File structure

```text
day_108_document_databases/
|-- day_108_document_databases.py
|-- day_108_document_databases.js
|-- day_108_document_databases.cpp
|-- day_108_document_databases.java
|-- day_108_document_databases.sql
|-- README.md
```

## What the implementations demonstrate

| File | Purpose |
|---|---|
| Python | Reference implementation with readable data structures and validation. |
| JavaScript | Equivalent workflow using JavaScript collections. |
| C++17 | Compiled implementation using standard-library containers. |
| Java 17 | Typed implementation using Java collections. |
| SQL | PostgreSQL schema, constraints, indexes and representative queries. |

The four application-language files are in-memory educational models. They do not connect to a live MongoDB, Cassandra, Neo4j or distributed cluster. The SQL implementation uses PostgreSQL features to demonstrate related data structures and query patterns; it is not a claim that PostgreSQL has identical semantics to a specialized NoSQL product.

## Key design decisions

The central question is: Model flexible JSON-like documents, validate shared fields, query nested attributes and perform safe partial updates.

Identify the entity or event being stored, the key used to locate it, the shape of the query, and the cost of writes or coordination. A design that makes one read fast may increase update work, storage, fan-out or operational complexity.

## Common mistakes

1. Selecting a data model before listing the application's access patterns.
2. Ignoring key cardinality, data growth or workload skew.
3. Treating an educational simulation as a production guarantee.
4. Returning partial or stale data without labelling its completeness or freshness.

## Run the programs

Use Python 3.10+, Node.js 18+, a C++17 compiler and Java 17. Run from this folder.

### Python
```powershell
py .\day_108_document_databases.py
```

### JavaScript
```powershell
node .\day_108_document_databases.js
```

### C++17
```powershell
g++ -std=c++17 -O2 -Wall -Wextra -pedantic .\day_108_document_databases.cpp -o .\day_108_document_databases.exe
.\day_108_document_databases.exe
```

### Java 17
```powershell
javac .\day_108_document_databases.java
java Day108DocumentDatabases
```

### PostgreSQL
```powershell
psql -U postgres -d your_database -f .\day_108_document_databases.sql
```

The SQL script uses PostgreSQL syntax and creates topic-specific objects. Run it in a disposable learning database. Inspect the statements before using any learning script against production data.

## Validation checklist

- [ ] Run the Python and JavaScript examples.
- [ ] Compile and run the C++17 implementation with warnings enabled.
- [ ] Compile and run the Java 17 implementation.
- [ ] Execute the SQL script in PostgreSQL.
- [ ] Modify a sample input and explain the changed output.
- [ ] Explain one performance, consistency or operational trade-off.

## Production considerations

These programs isolate the central model or algorithm for study; they are not production database engines or complete distributed protocols. Production deployment also requires persistence, concurrency control, security, access control, encryption, monitoring, backups, disaster recovery, migration planning, capacity limits and failure testing. Verify guarantees against the chosen database product and version.

## Extension exercise

Add category-specific fields and a validator.

## Completion outcome

After Day 108, you should be able to explain the document databases model and demonstrate its core operation in the five implementation formats.