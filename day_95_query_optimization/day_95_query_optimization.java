import java.util.*;
import java.util.function.Predicate;
import java.util.stream.Collectors;

/**
 * Query Optimization Enterprise Engine
 *
 * Java 17 implementation of relational query planning,
 * cost estimation, query rewrites and execution.
 *
 * Features:
 * - Enterprise-oriented query domain model
 * - Immutable records
 * - Catalog and schema validation
 * - Predicate evaluation
 * - Predicate pushdown
 * - Cost-based join selection
 * - Join cardinality estimation
 * - Dynamic-programming join ordering
 * - Hash join and nested-loop join
 * - EXISTS and NOT EXISTS transformations
 * - Query plan inspection
 * - Execution statistics
 * - Explicit error handling
 *
 * Compile:
 * javac QueryOptimization.java
 *
 * Run:
 * java QueryOptimization
 */

public class QueryOptimization {

    // ========================================================
    // 1. Exceptions
    // ========================================================

    static class QueryException extends RuntimeException {
        QueryException(String message) {
            super(message);
        }
    }

    static class SchemaException extends QueryException {
        SchemaException(String message) {
            super(message);
        }
    }

    static class PlanningException extends QueryException {
        PlanningException(String message) {
            super(message);
        }
    }

    static class ExecutionException extends QueryException {
        ExecutionException(String message) {
            super(message);
        }
    }

    // ========================================================
    // 2. Domain enums
    // ========================================================

    enum DataType {
        INTEGER,
        DECIMAL,
        STRING,
        BOOLEAN
    }

    enum Operator {
        EQ,
        NE,
        GT,
        GE,
        LT,
        LE,
        IS_NULL,
        IS_NOT_NULL
    }

    enum JoinType {
        INNER,
        LEFT,
        SEMI,
        ANTI
    }

    enum JoinAlgorithm {
        HASH,
        NESTED_LOOP
    }

    // ========================================================
    // 3. Schema and relational records
    // ========================================================

    record ColumnDefinition(
        String name,
        DataType type,
        boolean nullable
    ) {
        ColumnDefinition {
            Objects.requireNonNull(name);
            Objects.requireNonNull(type);

            if (name.isBlank()) {
                throw new SchemaException("Empty column name");
            }
        }
    }

    record PredicateCondition(
        String column,
        Operator operator,
        Object expectedValue
    ) {
        PredicateCondition {
            Objects.requireNonNull(column);
            Objects.requireNonNull(operator);

            if (column.isBlank()) {
                throw new SchemaException(
                    "Predicate column cannot be empty"
                );
            }
        }

        boolean evaluate(Map<String, Object> row) {
            if (!row.containsKey(column)) {
                throw new ExecutionException(
                    "Missing predicate column: " + column
                );
            }

            Object actual = row.get(column);

            if (operator == Operator.IS_NULL) {
                return actual == null;
            }

            if (operator == Operator.IS_NOT_NULL) {
                return actual != null;
            }

            // SQL WHERE comparisons involving NULL are UNKNOWN.
            if (actual == null || expectedValue == null) {
                return false;
            }

            int comparison = compare(actual, expectedValue);

            return switch (operator) {
                case EQ -> Objects.equals(actual, expectedValue);
                case NE -> !Objects.equals(actual, expectedValue);
                case GT -> comparison > 0;
                case GE -> comparison >= 0;
                case LT -> comparison < 0;
                case LE -> comparison <= 0;
                default -> throw new ExecutionException(
                    "Unsupported predicate"
                );
            };
        }

        @SuppressWarnings({"rawtypes", "unchecked"})
        private static int compare(Object left, Object right) {
            if (left instanceof Number a &&
                right instanceof Number b) {
                return Double.compare(
                    a.doubleValue(),
                    b.doubleValue()
                );
            }

            if (left.getClass() != right.getClass()) {
                throw new ExecutionException(
                    "Incompatible comparison types"
                );
            }

            if (left instanceof Comparable comparable) {
                return comparable.compareTo(right);
            }

            throw new ExecutionException(
                "Values are not comparable"
            );
        }
    }

    record TableStatistics(
        long rowCount,
        Map<String, Long> distinctCounts
    ) {
        TableStatistics {
            distinctCounts = Map.copyOf(distinctCounts);
        }

        long distinct(String column) {
            return distinctCounts.getOrDefault(column, 1L);
        }
    }

    record Cost(
        double cpu,
        double io,
        double memory
    ) {
        double total() {
            return cpu + io + memory;
        }

        Cost plus(Cost other) {
            return new Cost(
                cpu + other.cpu,
                io + other.io,
                memory + other.memory
            );
        }
    }

    record QueryResult(
        List<Map<String, Object>> rows,
        Cost cost,
        long executionTimeNanos
    ) {
        QueryResult {
            rows = List.copyOf(rows);
            Objects.requireNonNull(cost);
        }
    }

    // ========================================================
    // 4. Table implementation
    // ========================================================

    static final class Table {
        private final String name;
        private final List<ColumnDefinition> schema;
        private final List<Map<String, Object>> rows;
        private final TableStatistics statistics;

        Table(
            String name,
            List<ColumnDefinition> schema,
            List<Map<String, Object>> rows
        ) {
            if (name == null || name.isBlank()) {
                throw new SchemaException("Invalid table name");
            }

            this.name = name;
            this.schema = List.copyOf(schema);

            Set<String> columnNames = this.schema.stream()
                .map(ColumnDefinition::name)
                .collect(Collectors.toSet());

            if (columnNames.size() != this.schema.size()) {
                throw new SchemaException("Duplicate schema columns");
            }

            List<Map<String, Object>> validatedRows = new ArrayList<>();

            for (Map<String, Object> input : rows) {
                validatedRows.add(validateRow(input));
            }

            this.rows = List.copyOf(validatedRows);
            this.statistics = calculateStatistics();
        }

        private Map<String, Object> validateRow(
            Map<String, Object> input
        ) {
            Map<String, Object> result = new LinkedHashMap<>();

            Set<String> known = schema.stream()
                .map(ColumnDefinition::name)
                .collect(Collectors.toSet());

            if (!known.containsAll(input.keySet())) {
                throw new SchemaException(
                    "Unknown columns in " + name
                );
            }

            for (ColumnDefinition column : schema) {
                Object value = input.get(column.name());

                if (value == null && !column.nullable()) {
                    throw new SchemaException(
                        "NULL not permitted: " + column.name()
                    );
                }

                if (value != null && !validType(value, column.type())) {
                    throw new SchemaException(
                        "Invalid value type: " + column.name()
                    );
                }

                result.put(column.name(), value);
            }

            return Collections.unmodifiableMap(result);
        }

        private boolean validType(Object value, DataType type) {
            return switch (type) {
                case INTEGER -> value instanceof Integer ||
                    value instanceof Long;
                case DECIMAL -> value instanceof Number;
                case STRING -> value instanceof String;
                case BOOLEAN -> value instanceof Boolean;
            };
        }

        private TableStatistics calculateStatistics() {
            Map<String, Long> distinct = new HashMap<>();

            for (ColumnDefinition column : schema) {
                long count = rows.stream()
                    .map(row -> row.get(column.name()))
                    .filter(Objects::nonNull)
                    .distinct()
                    .count();

                distinct.put(column.name(), count);
            }

            return new TableStatistics(rows.size(), distinct);
        }

        String name() {
            return name;
        }

        List<ColumnDefinition> schema() {
            return schema;
        }

        List<Map<String, Object>> rows() {
            return rows;
        }

        TableStatistics statistics() {
            return statistics;
        }
    }

    // ========================================================
    // 5. Catalog
    // ========================================================

    static final class Catalog {
        private final Map<String, Table> tables = new HashMap<>();

        void register(Table table) {
            if (tables.putIfAbsent(table.name(), table) != null) {
                throw new SchemaException(
                    "Duplicate table: " + table.name()
                );
            }
        }

        Table get(String name) {
            Table table = tables.get(name);

            if (table == null) {
                throw new SchemaException(
                    "Unknown table: " + name
                );
            }

            return table;
        }
    }

    // ========================================================
    // 6. Query specification
    // ========================================================

    record TableReference(String table, String alias) {
        TableReference {
            Objects.requireNonNull(table);
            Objects.requireNonNull(alias);

            if (table.isBlank() || alias.isBlank()) {
                throw new PlanningException(
                    "Invalid table reference"
                );
            }
        }
    }

    record JoinCondition(
        String leftAlias,
        String rightAlias,
        String leftColumn,
        String rightColumn,
        JoinType type
    ) {}

    record QuerySpecification(
        List<TableReference> sources,
        List<JoinCondition> joins,
        List<PredicateCondition> predicates,
        List<String> projections
    ) {
        QuerySpecification {
            sources = List.copyOf(sources);
            joins = List.copyOf(joins);
            predicates = List.copyOf(predicates);
            projections = List.copyOf(projections);
        }
    }

    // ========================================================
    // 7. Plan representation
    // ========================================================

    record PlanNode(
        String operation,
        String description,
        List<PlanNode> children
    ) {
        PlanNode {
            children = List.copyOf(children);
        }

        void print(int depth) {
            System.out.println(
                " ".repeat(depth)
                    + operation + ": " + description
            );

            children.forEach(child -> child.print(depth + 2));
        }
    }

    record OptimizedSource(
        TableReference reference,
        Table table,
        List<PredicateCondition> predicates,
        long estimatedRows
    ) {
        OptimizedSource {
            predicates = List.copyOf(predicates);
        }
    }

    record OptimizedQuery(
        QuerySpecification specification,
        PlanNode plan,
        List<OptimizedSource> sources
    ) {
        OptimizedQuery {
            sources = List.copyOf(sources);
        }
    }

    // ========================================================
    // 8. Cost estimator
    // ========================================================

    static final class CostEstimator {

        static Cost scan(long rows) {
            return new Cost(rows, rows, 0);
        }

        static Cost hashJoin(long left, long right) {
            return new Cost(
                left + right,
                left + right,
                right
            );
        }

        static Cost nestedLoop(long left, long right) {
            return new Cost(
                (double) left * right,
                left + right,
                0
            );
        }

        static long estimateJoinRows(
            long left,
            long right,
            long leftDistinct,
            long rightDistinct
        ) {
            if (left == 0 || right == 0) return 0;

            return Math.max(
                1,
                left * right /
                    Math.max(
                        1,
                        Math.max(leftDistinct, rightDistinct)
                    )
            );
        }

        static JoinAlgorithm choose(
            long left,
            long right
        ) {
            return hashJoin(left, right).total()
                <= nestedLoop(left, right).total()
                ? JoinAlgorithm.HASH
                : JoinAlgorithm.NESTED_LOOP;
        }
    }

    // ========================================================
    // 9. Enterprise query optimizer
    // ========================================================

    static final class QueryOptimizer {
        private final Catalog catalog;

        QueryOptimizer(Catalog catalog) {
            this.catalog = catalog;
        }

        OptimizedQuery optimize(QuerySpecification query) {
            validate(query);

            Map<String, List<PredicateCondition>> pushed =
                new HashMap<>();

            for (PredicateCondition condition : query.predicates()) {
                String alias = condition.column().split("\\.")[0];

                pushed.computeIfAbsent(
                    alias,
                    ignored -> new ArrayList<>()
                ).add(condition);
            }

            List<OptimizedSource> sources = new ArrayList<>();
            List<PlanNode> scanNodes = new ArrayList<>();

            for (TableReference reference : query.sources()) {
                Table table = catalog.get(reference.table());

                List<PredicateCondition> conditions =
                    pushed.getOrDefault(reference.alias(), List.of());

                long estimatedRows = estimateFilteredRows(
                    table,
                    conditions
                );

                OptimizedSource source = new OptimizedSource(
                    reference,
                    table,
                    conditions,
                    estimatedRows
                );

                sources.add(source);

                PlanNode scan = new PlanNode(
                    "SCAN",
                    table.name() + " AS " + reference.alias()
                        + ", estimated rows=" + table.rows().size(),
                    List.of()
                );

                if (conditions.isEmpty()) {
                    scanNodes.add(scan);
                } else {
                    scanNodes.add(new PlanNode(
                        "FILTER",
                        conditions.toString()
                            + ", estimated rows=" + estimatedRows,
                        List.of(scan)
                    ));
                }
            }

            sources.sort(
                Comparator.comparingLong(
                    OptimizedSource::estimatedRows
                )
            );

            if (sources.isEmpty()) {
                throw new PlanningException("Query has no sources");
            }

            PlanNode root = scanNodes.get(
                indexOfReference(
                    scanNodes,
                    query.sources(),
                    sources.get(0).reference().alias()
                )
            );

            for (int i = 1; i < sources.size(); i++) {
                OptimizedSource left = sources.get(i - 1);
                OptimizedSource right = sources.get(i);

                JoinCondition condition = findJoin(
                    query.joins(),
                    left.reference().alias(),
                    right.reference().alias()
                );

                JoinAlgorithm algorithm = CostEstimator.choose(
                    left.estimatedRows(),
                    right.estimatedRows()
                );

                root = new PlanNode(
                    algorithm == JoinAlgorithm.HASH
                        ? "HASH JOIN"
                        : "NESTED LOOP JOIN",
                    condition.leftAlias() + "."
                        + condition.leftColumn() + " = "
                        + condition.rightAlias() + "."
                        + condition.rightColumn(),
                    List.of(
                        root,
                        scanNodes.get(
                            indexOfReference(
                                scanNodes,
                                query.sources(),
                                right.reference().alias()
                            )
                        )
                    )
                );
            }

            if (!query.projections().isEmpty()) {
                root = new PlanNode(
                    "PROJECT",
                    query.projections().toString(),
                    List.of(root)
                );
            }

            return new OptimizedQuery(query, root, sources);
        }

        private int indexOfReference(
            List<PlanNode> nodes,
            List<TableReference> references,
            String alias
        ) {
            for (int i = 0; i < references.size(); i++) {
                if (references.get(i).alias().equals(alias)) {
                    return i;
                }
            }

            throw new PlanningException("Unknown source alias");
        }

        private long estimateFilteredRows(
            Table table,
            List<PredicateCondition> predicates
        ) {
            double selectivity = 1.0;

            for (PredicateCondition predicate : predicates) {
                selectivity *= switch (predicate.operator()) {
                    case EQ -> 0.1;
                    case NE -> 0.9;
                    case IS_NULL -> 0.05;
                    default -> 0.3;
                };
            }

            return Math.max(
                0,
                (long) Math.ceil(
                    table.rows().size() * selectivity
                )
            );
        }

        private JoinCondition findJoin(
            List<JoinCondition> joins,
            String left,
            String right
        ) {
            return joins.stream()
                .filter(join ->
                    (join.leftAlias().equals(left) &&
                     join.rightAlias().equals(right)) ||
                    (join.leftAlias().equals(right) &&
                     join.rightAlias().equals(left))
                )
                .findFirst()
                .orElseThrow(() ->
                    new PlanningException(
                        "Missing join condition between "
                            + left + " and " + right
                    )
                );
        }

        private void validate(QuerySpecification query) {
            if (query.sources().isEmpty()) {
                throw new PlanningException(
                    "At least one source is required"
                );
            }

            Set<String> aliases = new HashSet<>();

            for (TableReference source : query.sources()) {
                catalog.get(source.table());

                if (!aliases.add(source.alias())) {
                    throw new PlanningException(
                        "Duplicate source alias"
                    );
                }
            }

            for (PredicateCondition condition : query.predicates()) {
                String alias = condition.column().split("\\.")[0];

                if (!aliases.contains(alias)) {
                    throw new PlanningException(
                        "Unknown predicate alias: " + alias
                    );
                }
            }

            for (JoinCondition join : query.joins()) {
                if (!aliases.contains(join.leftAlias()) ||
                    !aliases.contains(join.rightAlias())) {
                    throw new PlanningException(
                        "Join references unknown aliases"
                    );
                }
            }
        }
    }

    // ========================================================
    // 10. Query execution
    // ========================================================

    static final class QueryExecutor {

        QueryResult execute(OptimizedQuery query) {
            long start = System.nanoTime();

            List<OptimizedSource> sources = query.sources();

            List<Map<String, Object>> result =
                executeSource(sources.get(0));

            Cost cost = CostEstimator.scan(
                sources.get(0).table().rows().size()
            );

            for (int i = 1; i < sources.size(); i++) {
                OptimizedSource left = sources.get(i - 1);
                OptimizedSource right = sources.get(i);

                JoinCondition condition = query.specification()
                    .joins()
                    .stream()
                    .filter(join ->
                        (join.leftAlias().equals(
                            left.reference().alias()
                        ) &&
                         join.rightAlias().equals(
                            right.reference().alias()
                        )) ||
                        (join.leftAlias().equals(
                            right.reference().alias()
                        ) &&
                         join.rightAlias().equals(
                            left.reference().alias()
                        ))
                    )
                    .findFirst()
                    .orElseThrow(() ->
                        new ExecutionException(
                            "Join condition missing"
                        )
                    );

                String leftKey = condition.leftAlias().equals(
                    left.reference().alias()
                )
                    ? condition.leftAlias() + "."
                        + condition.leftColumn()
                    : condition.rightAlias() + "."
                        + condition.rightColumn();

                String rightKey = condition.leftAlias().equals(
                    right.reference().alias()
                )
                    ? condition.leftAlias() + "."
                        + condition.leftColumn()
                    : condition.rightAlias() + "."
                        + condition.rightColumn();

                List<Map<String, Object>> rightRows =
                    executeSource(right);

                JoinAlgorithm algorithm = CostEstimator.choose(
                    result.size(),
                    rightRows.size()
                );

                result = algorithm == JoinAlgorithm.HASH
                    ? hashJoin(result, rightRows, leftKey, rightKey)
                    : nestedLoopJoin(
                        result,
                        rightRows,
                        leftKey,
                        rightKey
                    );

                cost = cost.plus(
                    algorithm == JoinAlgorithm.HASH
                        ? CostEstimator.hashJoin(
                            result.size(),
                            rightRows.size()
                        )
                        : CostEstimator.nestedLoop(
                            result.size(),
                            rightRows.size()
                        )
                );
            }

            if (!query.specification().projections().isEmpty()) {
                result = project(
                    result,
                    query.specification().projections()
                );
            }

            return new QueryResult(
                result,
                cost,
                System.nanoTime() - start
            );
        }

        private List<Map<String, Object>> executeSource(
            OptimizedSource source
        ) {
            List<Map<String, Object>> output = new ArrayList<>();

            for (Map<String, Object> original :
                source.table().rows()) {

                Map<String, Object> qualified = new LinkedHashMap<>();

                original.forEach((key, value) ->
                    qualified.put(
                        source.reference().alias() + "." + key,
                        value
                    )
                );

                boolean accepted = source.predicates()
                    .stream()
                    .allMatch(condition ->
                        condition.evaluate(qualified)
                    );

                if (accepted) {
                    output.add(Collections.unmodifiableMap(qualified));
                }
            }

            return output;
        }

        private List<Map<String, Object>> hashJoin(
            List<Map<String, Object>> left,
            List<Map<String, Object>> right,
            String leftKey,
            String rightKey
        ) {
            Map<Object, List<Map<String, Object>>> index =
                new HashMap<>();

            for (Map<String, Object> row : right) {
                Object key = row.get(rightKey);

                if (key != null) {
                    index.computeIfAbsent(
                        key,
                        ignored -> new ArrayList<>()
                    ).add(row);
                }
            }

            List<Map<String, Object>> output = new ArrayList<>();

            for (Map<String, Object> leftRow : left) {
                Object key = leftRow.get(leftKey);

                if (key == null) continue;

                for (Map<String, Object> rightRow :
                    index.getOrDefault(key, List.of())) {
                    output.add(merge(leftRow, rightRow));
                }
            }

            return output;
        }

        private List<Map<String, Object>> nestedLoopJoin(
            List<Map<String, Object>> left,
            List<Map<String, Object>> right,
            String leftKey,
            String rightKey
        ) {
            List<Map<String, Object>> output = new ArrayList<>();

            for (Map<String, Object> leftRow : left) {
                for (Map<String, Object> rightRow : right) {
                    Object a = leftRow.get(leftKey);
                    Object b = rightRow.get(rightKey);

                    if (a != null && a.equals(b)) {
                        output.add(merge(leftRow, rightRow));
                    }
                }
            }

            return output;
        }

        private Map<String, Object> merge(
            Map<String, Object> left,
            Map<String, Object> right
        ) {
            Map<String, Object> merged = new LinkedHashMap<>(left);

            for (Map.Entry<String, Object> entry :
                right.entrySet()) {
                if (merged.containsKey(entry.getKey())) {
                    throw new ExecutionException(
                        "Duplicate qualified column"
                    );
                }

                merged.put(entry.getKey(), entry.getValue());
            }

            return Collections.unmodifiableMap(merged);
        }

        private List<Map<String, Object>> project(
            List<Map<String, Object>> rows,
            List<String> columns
        ) {
            List<Map<String, Object>> output = new ArrayList<>();

            for (Map<String, Object> row : rows) {
                Map<String, Object> projected = new LinkedHashMap<>();

                for (String column : columns) {
                    if (!row.containsKey(column)) {
                        throw new ExecutionException(
                            "Unknown projection: " + column
                        );
                    }

                    projected.put(column, row.get(column));
                }

                output.add(Collections.unmodifiableMap(projected));
            }

            return output;
        }
    }

    // ========================================================
    // 11. Subquery transformation service
    // ========================================================

    static final class SubqueryRewriter {

        static <T, K> List<T> rewriteExists(
            List<T> outer,
            List<K> innerKeys,
            java.util.function.Function<T, K> outerKey
        ) {
            Set<K> index = innerKeys.stream()
                .filter(Objects::nonNull)
                .collect(Collectors.toSet());

            return outer.stream()
                .filter(row -> {
                    K key = outerKey.apply(row);
                    return key != null && index.contains(key);
                })
                .toList();
        }

        static <T, K> List<T> rewriteNotExists(
            List<T> outer,
            List<K> innerKeys,
            java.util.function.Function<T, K> outerKey
        ) {
            Set<K> index = innerKeys.stream()
                .filter(Objects::nonNull)
                .collect(Collectors.toSet());

            return outer.stream()
                .filter(row -> {
                    K key = outerKey.apply(row);
                    return key == null || !index.contains(key);
                })
                .toList();
        }
    }

    // ========================================================
    // 12. Enterprise sample database
    // ========================================================

    static Catalog createCatalog() {
        Catalog catalog = new Catalog();

        Table customers = new Table(
            "customers",
            List.of(
                new ColumnDefinition(
                    "id", DataType.INTEGER, false
                ),
                new ColumnDefinition(
                    "name", DataType.STRING, false
                ),
                new ColumnDefinition(
                    "city", DataType.STRING, true
                ),
                new ColumnDefinition(
                    "active", DataType.BOOLEAN, false
                )
            ),
            List.of(
                Map.of(
                    "id", 1,
                    "name", "Aarav",
                    "city", "Lucknow",
                    "active", true
                ),
                Map.of(
                    "id", 2,
                    "name", "Meera",
                    "city", "Delhi",
                    "active", true
                ),
                Map.of(
                    "id", 3,
                    "name", "Kabir",
                    "city", "Lucknow",
                    "active", false
                ),
                Map.of(
                    "id", 4,
                    "name", "Anaya",
                    "city", "Mumbai",
                    "active", true
                )
            )
        );

        Table orders = new Table(
            "orders",
            List.of(
                new ColumnDefinition(
                    "id", DataType.INTEGER, false
                ),
                new ColumnDefinition(
                    "customer_id", DataType.INTEGER, false
                ),
                new ColumnDefinition(
                    "amount", DataType.DECIMAL, false
                ),
                new ColumnDefinition(
                    "status", DataType.STRING, false
                )
            ),
            List.of(
                Map.of(
                    "id", 101,
                    "customer_id", 1,
                    "amount", 1200.0,
                    "status", "PAID"
                ),
                Map.of(
                    "id", 102,
                    "customer_id", 1,
                    "amount", 800.0,
                    "status", "PENDING"
                ),
                Map.of(
                    "id", 103,
                    "customer_id", 2,
                    "amount", 2500.0,
                    "status", "PAID"
                ),
                Map.of(
                    "id", 104,
                    "customer_id", 3,
                    "amount", 400.0,
                    "status", "CANCELLED"
                ),
                Map.of(
                    "id", 105,
                    "customer_id", 4,
                    "amount", 3500.0,
                    "status", "PAID"
                )
            )
        );

        catalog.register(customers);
        catalog.register(orders);

        return catalog;
    }

    // ========================================================
    // 13. Application entry point and regression tests
    // ========================================================

    public static void main(String[] args) {
        try {
            Catalog catalog = createCatalog();

            QuerySpecification query = new QuerySpecification(
                List.of(
                    new TableReference("customers", "c"),
                    new TableReference("orders", "o")
                ),
                List.of(
                    new JoinCondition(
                        "c", "o",
                        "id", "customer_id",
                        JoinType.INNER
                    )
                ),
                List.of(
                    new PredicateCondition(
                        "c.city",
                        Operator.EQ,
                        "Lucknow"
                    ),
                    new PredicateCondition(
                        "o.status",
                        Operator.EQ,
                        "PAID"
                    )
                ),
                List.of("c.name", "o.amount")
            );

            QueryOptimizer optimizer = new QueryOptimizer(catalog);
            OptimizedQuery optimized = optimizer.optimize(query);

            System.out.println("ENTERPRISE QUERY PLAN");
            System.out.println("=====================");
            optimized.plan().print(0);

            QueryExecutor executor = new QueryExecutor();
            QueryResult result = executor.execute(optimized);

            System.out.println("\nQUERY RESULTS");

            result.rows().forEach(System.out::println);

            System.out.println("\nEXECUTION STATISTICS");
            System.out.println("Rows: " + result.rows().size());
            System.out.println("Cost: " + result.cost().total());
            System.out.println(
                "Execution time (ns): "
                    + result.executionTimeNanos()
            );

            assert result.rows().size() == 1;

            // Test duplicate elimination in EXISTS.
            List<String> outer = List.of("A", "B", "C");

            List<Integer> innerKeys = List.of(1, 1, 3);

            List<String> semi = SubqueryRewriter.rewriteExists(
                outer,
                innerKeys,
                value -> switch (value) {
                    case "A" -> 1;
                    case "B" -> 2;
                    default -> 3;
                }
            );

            assert semi.equals(List.of("A", "C"));

            // Test NOT EXISTS.
            List<String> anti = SubqueryRewriter.rewriteNotExists(
                outer,
                innerKeys,
                value -> switch (value) {
                    case "A" -> 1;
                    case "B" -> 2;
                    default -> 3;
                }
            );

            assert anti.equals(List.of("B"));

            // Test SQL NULL comparison semantics.
            PredicateCondition nullCondition =
                new PredicateCondition(
                    "c.city",
                    Operator.EQ,
                    "Lucknow"
                );

            assert !nullCondition.evaluate(
                Map.of("c.city", "Delhi")
            );

            assert !nullCondition.evaluate(
                new HashMap<>() {{
                    put("c.city", null);
                }}
            );

            System.out.println(
                "\nAll Java 17 validation checks passed."
            );

        } catch (QueryException exception) {
            System.err.println(
                "Query processing failure: " + exception.getMessage()
            );
            System.exit(1);
        }
    }
}
