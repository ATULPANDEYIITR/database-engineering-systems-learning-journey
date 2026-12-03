import java.util.*;
import java.util.stream.Collectors;

/**
 * Enterprise Index Optimization Engine.
 *
 * Java 17
 * Concepts:
 * - Selectivity estimation
 * - Composite B-tree indexes
 * - Covering indexes
 * - Query workload analysis
 * - Index governance
 * - Validation and immutable domain objects
 */
public class IndexOptimizationEngine {

    // ========================================================
    // 1. ENUMERATIONS
    // ========================================================

    enum PredicateType {
        EQUALITY,
        RANGE
    }

    enum IndexType {
        BTREE,
        HASH
    }

    enum IndexState {
        ACTIVE,
        DISABLED,
        INVALID
    }

    // ========================================================
    // 2. CUSTOM EXCEPTIONS
    // ========================================================

    static class OptimizationException
            extends RuntimeException {

        OptimizationException(String message) {
            super(message);
        }
    }

    static class PolicyViolationException
            extends RuntimeException {

        PolicyViolationException(String message) {
            super(message);
        }
    }

    // ========================================================
    // 3. COLUMN STATISTICS
    // ========================================================

    record ColumnStatistics(
            String name,
            long distinctValues,
            double nullFraction
    ) {

        ColumnStatistics {
            Objects.requireNonNull(name);

            if (name.isBlank()) {
                throw new IllegalArgumentException(
                    "Column name cannot be blank."
                );
            }

            if (distinctValues < 1) {
                throw new IllegalArgumentException(
                    "Distinct values must be positive."
                );
            }

            if (nullFraction < 0 || nullFraction > 1) {
                throw new IllegalArgumentException(
                    "Invalid null fraction."
                );
            }
        }

        double equalitySelectivity() {
            return (1.0 - nullFraction) / distinctValues;
        }

        double rangeSelectivity(double fraction) {
            if (fraction <= 0 || fraction > 1) {
                throw new IllegalArgumentException(
                    "Range fraction must be in (0,1]."
                );
            }

            return fraction;
        }
    }

    // ========================================================
    // 4. QUERY DOMAIN
    // ========================================================

    record Predicate(
            String column,
            PredicateType type,
            double rangeFraction
    ) {

        Predicate {
            Objects.requireNonNull(column);
            Objects.requireNonNull(type);

            if (column.isBlank()) {
                throw new IllegalArgumentException(
                    "Predicate column cannot be blank."
                );
            }

            if (
                type == PredicateType.RANGE &&
                (rangeFraction <= 0 || rangeFraction > 1)
            ) {
                throw new IllegalArgumentException(
                    "Invalid range fraction."
                );
            }
        }
    }

    record Query(
            String id,
            List<Predicate> predicates,
            Set<String> projection,
            List<String> orderBy,
            int frequency
    ) {

        Query {
            Objects.requireNonNull(id);
            Objects.requireNonNull(predicates);
            Objects.requireNonNull(projection);
            Objects.requireNonNull(orderBy);

            if (id.isBlank() || frequency < 1) {
                throw new IllegalArgumentException(
                    "Invalid query identity or frequency."
                );
            }

            predicates = List.copyOf(predicates);
            projection = Set.copyOf(projection);
            orderBy = List.copyOf(orderBy);
        }
    }

    // ========================================================
    // 5. INDEX DOMAIN
    // ========================================================

    record IndexDefinition(
            String name,
            List<String> keyColumns,
            List<String> includedColumns,
            IndexType type,
            IndexState state,
            boolean unique
    ) {

        IndexDefinition {
            Objects.requireNonNull(name);
            Objects.requireNonNull(keyColumns);
            Objects.requireNonNull(includedColumns);
            Objects.requireNonNull(type);
            Objects.requireNonNull(state);

            if (name.isBlank() || keyColumns.isEmpty()) {
                throw new IllegalArgumentException(
                    "Index name and keys are required."
                );
            }

            keyColumns = List.copyOf(keyColumns);
            includedColumns = List.copyOf(includedColumns);

            Set<String> all = new HashSet<>();

            for (String column : keyColumns) {
                if (!all.add(column)) {
                    throw new IllegalArgumentException(
                        "Duplicate index key."
                    );
                }
            }

            for (String column : includedColumns) {
                if (!all.add(column)) {
                    throw new IllegalArgumentException(
                        "Duplicate included column."
                    );
                }
            }
        }

        Set<String> availableColumns() {
            Set<String> result = new HashSet<>(keyColumns);
            result.addAll(includedColumns);
            return Collections.unmodifiableSet(result);
        }

        boolean covers(Set<String> projection) {
            return availableColumns().containsAll(projection);
        }
    }

    // ========================================================
    // 6. REPOSITORY CATALOG
    // ========================================================

    static final class TableCatalog {

        private final String name;
        private final long rowCount;

        private final Map<String, ColumnStatistics> statistics =
                new LinkedHashMap<>();

        private final Map<String, IndexDefinition> indexes =
                new LinkedHashMap<>();

        TableCatalog(String name, long rowCount) {
            if (
                name == null ||
                name.isBlank() ||
                rowCount < 1
            ) {
                throw new IllegalArgumentException(
                    "Invalid table definition."
                );
            }

            this.name = name;
            this.rowCount = rowCount;
        }

        void registerColumn(ColumnStatistics column) {
            if (
                statistics.putIfAbsent(
                    column.name(),
                    column
                ) != null
            ) {
                throw new PolicyViolationException(
                    "Column already registered: " + column.name()
                );
            }
        }

        void validateColumn(String column) {
            if (!statistics.containsKey(column)) {
                throw new OptimizationException(
                    "Unknown column: " + column
                );
            }
        }

        ColumnStatistics getStatistics(String column) {
            validateColumn(column);
            return statistics.get(column);
        }

        void registerIndex(IndexDefinition index) {
            if (indexes.containsKey(index.name())) {
                throw new PolicyViolationException(
                    "Duplicate index: " + index.name()
                );
            }

            index.keyColumns().forEach(this::validateColumn);
            index.includedColumns().forEach(this::validateColumn);

            indexes.put(index.name(), index);
        }

        Collection<IndexDefinition> getIndexes() {
            return Collections.unmodifiableCollection(
                indexes.values()
            );
        }

        long getRowCount() {
            return rowCount;
        }

        String getName() {
            return name;
        }
    }

    // ========================================================
    // 7. SELECTIVITY SERVICE
    // ========================================================

    static final class SelectivityService {

        private final TableCatalog catalog;

        SelectivityService(TableCatalog catalog) {
            this.catalog = catalog;
        }

        double estimate(Query query) {
            double result = 1.0;

            for (Predicate predicate : query.predicates()) {
                ColumnStatistics statistics =
                        catalog.getStatistics(
                            predicate.column()
                        );

                double factor =
                        predicate.type() == PredicateType.EQUALITY
                        ? statistics.equalitySelectivity()
                        : statistics.rangeSelectivity(
                            predicate.rangeFraction()
                        );

                result *= factor;
            }

            return Math.max(0, Math.min(1, result));
        }

        double estimatedRows(Query query) {
            return catalog.getRowCount() * estimate(query);
        }
    }

    // ========================================================
    // 8. REVIEW RESULT
    // ========================================================

    record IndexEvaluation(
            String indexName,
            boolean usable,
            boolean covering,
            boolean orderCovered,
            List<String> matchedKeys,
            double selectivity,
            double estimatedRows,
            double estimatedCost,
            double score
    ) {}

    // ========================================================
    // 9. INDEX GOVERNANCE SERVICE
    // ========================================================

    static final class IndexGovernanceService {

        private final TableCatalog catalog;
        private final SelectivityService selectivityService;

        IndexGovernanceService(TableCatalog catalog) {
            this.catalog = catalog;
            this.selectivityService =
                    new SelectivityService(catalog);
        }

        void validateQuery(Query query) {
            for (Predicate predicate : query.predicates()) {
                catalog.validateColumn(predicate.column());
            }

            query.projection().forEach(
                catalog::validateColumn
            );

            query.orderBy().forEach(
                catalog::validateColumn
            );
        }

        IndexEvaluation evaluate(
                Query query,
                IndexDefinition index
        ) {
            validateQuery(query);

            if (index.state() != IndexState.ACTIVE) {
                return new IndexEvaluation(
                    index.name(),
                    false,
                    false,
                    false,
                    List.of(),
                    1,
                    0,
                    0,
                    0
                );
            }

            Map<String, Predicate> predicateMap =
                    query.predicates().stream()
                    .collect(Collectors.toMap(
                        Predicate::column,
                        predicate -> predicate,
                        (first, second) -> second
                    ));

            double selectivity = 1.0;
            List<String> matchedKeys = new ArrayList<>();

            for (String key : index.keyColumns()) {
                Predicate predicate = predicateMap.get(key);

                if (predicate == null) {
                    break;
                }

                ColumnStatistics stats =
                        catalog.getStatistics(key);

                if (predicate.type() == PredicateType.EQUALITY) {
                    selectivity *= stats.equalitySelectivity();
                } else {
                    selectivity *= stats.rangeSelectivity(
                        predicate.rangeFraction()
                    );
                }

                matchedKeys.add(key);

                if (predicate.type() == PredicateType.RANGE) {
                    break;
                }
            }

            if (matchedKeys.isEmpty()) {
                return new IndexEvaluation(
                    index.name(),
                    false,
                    false,
                    false,
                    List.of(),
                    1,
                    0,
                    0,
                    0
                );
            }

            double rows =
                    catalog.getRowCount() * selectivity;

            boolean covering =
                    index.covers(query.projection());

            boolean orderCovered = true;

            if (!query.orderBy().isEmpty()) {
                int offset = matchedKeys.size();

                if (
                    offset + query.orderBy().size() >
                    index.keyColumns().size()
                ) {
                    orderCovered = false;
                } else {
                    for (
                        int i = 0;
                        i < query.orderBy().size();
                        i++
                    ) {
                        if (!index.keyColumns()
                                .get(offset + i)
                                .equals(query.orderBy().get(i))) {
                            orderCovered = false;
                            break;
                        }
                    }
                }
            }

            double cost =
                    Math.log(catalog.getRowCount() + 1.0)
                    / Math.log(2.0)
                    + rows * (covering ? 0.15 : 1.0);

            if (!covering) {
                cost += rows * 0.25;
            }

            if (!orderCovered) {
                cost += rows * Math.log(
                    Math.max(2.0, rows)
                ) / Math.log(2.0);
            }

            double score = Math.max(
                0,
                Math.min(
                    100,
                    (1 - cost / catalog.getRowCount()) * 100
                )
            );

            return new IndexEvaluation(
                index.name(),
                true,
                covering,
                orderCovered,
                List.copyOf(matchedKeys),
                selectivity,
                rows,
                cost,
                score
            );
        }

        List<IndexEvaluation> recommend(Query query) {
            return catalog.getIndexes().stream()
                    .map(index -> evaluate(query, index))
                    .filter(IndexEvaluation::usable)
                    .sorted(
                        Comparator.comparingDouble(
                            IndexEvaluation::score
                        ).reversed()
                    )
                    .toList();
        }

        IndexDefinition suggest(Query query) {
            validateQuery(query);

            List<String> equality = query.predicates()
                    .stream()
                    .filter(p ->
                        p.type() == PredicateType.EQUALITY
                    )
                    .map(Predicate::column)
                    .distinct()
                    .toList();

            List<String> ranges = query.predicates()
                    .stream()
                    .filter(p ->
                        p.type() == PredicateType.RANGE
                    )
                    .map(Predicate::column)
                    .distinct()
                    .toList();

            List<String> keys = new ArrayList<>(equality);
            keys.addAll(ranges);

            if (keys.isEmpty()) {
                throw new OptimizationException(
                    "No searchable predicates."
                );
            }

            List<String> included = query.projection()
                    .stream()
                    .filter(column -> !keys.contains(column))
                    .sorted()
                    .toList();

            return new IndexDefinition(
                "idx_suggested_" + query.id().toLowerCase(),
                keys,
                included,
                IndexType.BTREE,
                IndexState.ACTIVE,
                false
            );
        }
    }

    // ========================================================
    // 10. WORKLOAD GOVERNANCE
    // ========================================================

    record WorkloadReport(
        String queryId,
        double frequency,
        double selectivity,
        double estimatedRows,
        String selectedIndex,
        double score
    ) {}

    static final class WorkloadService {

        private final IndexGovernanceService governance;
        private final SelectivityService selectivity;

        WorkloadService(
                IndexGovernanceService governance,
                TableCatalog catalog
        ) {
            this.governance = governance;
            this.selectivity = new SelectivityService(catalog);
        }

        List<WorkloadReport> evaluate(List<Query> workload) {
            return workload.stream()
                    .map(query -> {
                        List<IndexEvaluation> evaluations =
                                governance.recommend(query);

                        IndexEvaluation best =
                                evaluations.isEmpty()
                                ? null
                                : evaluations.getFirst();

                        return new WorkloadReport(
                            query.id(),
                            query.frequency(),
                            selectivity.estimate(query),
                            selectivity.estimatedRows(query),
                            best == null
                                ? "TABLE SCAN"
                                : best.indexName(),
                            best == null ? 0 : best.score()
                        );
                    })
                    .toList();
        }
    }

    // ========================================================
    // 11. ENTERPRISE EXECUTION
    // ========================================================

    public static void main(String[] args) {

        TableCatalog orders =
                new TableCatalog("orders", 1_000_000);

        orders.registerColumn(
            new ColumnStatistics("order_id", 1_000_000, 0)
        );

        orders.registerColumn(
            new ColumnStatistics("tenant_id", 500, 0)
        );

        orders.registerColumn(
            new ColumnStatistics("customer_id", 100_000, 0)
        );

        orders.registerColumn(
            new ColumnStatistics("status", 5, 0)
        );

        orders.registerColumn(
            new ColumnStatistics("created_at", 3650, 0)
        );

        orders.registerColumn(
            new ColumnStatistics("total_amount", 50000, 0)
        );

        orders.registerIndex(
            new IndexDefinition(
                "idx_tenant_status_date",
                List.of(
                    "tenant_id",
                    "status",
                    "created_at"
                ),
                List.of(
                    "customer_id",
                    "total_amount"
                ),
                IndexType.BTREE,
                IndexState.ACTIVE,
                false
            )
        );

        orders.registerIndex(
            new IndexDefinition(
                "idx_customer",
                List.of("customer_id"),
                List.of(),
                IndexType.BTREE,
                IndexState.ACTIVE,
                false
            )
        );

        orders.registerIndex(
            new IndexDefinition(
                "idx_status",
                List.of("status"),
                List.of(),
                IndexType.BTREE,
                IndexState.ACTIVE,
                false
            )
        );

        Query q1 = new Query(
            "Q1",
            List.of(
                new Predicate(
                    "tenant_id",
                    PredicateType.EQUALITY,
                    0.10
                ),
                new Predicate(
                    "status",
                    PredicateType.EQUALITY,
                    0.10
                ),
                new Predicate(
                    "created_at",
                    PredicateType.RANGE,
                    0.05
                )
            ),
            Set.of(
                "customer_id",
                "total_amount",
                "created_at"
            ),
            List.of("created_at"),
            500
        );

        Query q2 = new Query(
            "Q2",
            List.of(
                new Predicate(
                    "customer_id",
                    PredicateType.EQUALITY,
                    0.10
                )
            ),
            Set.of("order_id", "total_amount"),
            List.of(),
            100
        );

        Query q3 = new Query(
            "Q3",
            List.of(
                new Predicate(
                    "created_at",
                    PredicateType.RANGE,
                    0.01
                )
            ),
            Set.of("order_id", "total_amount"),
            List.of(),
            50
        );

        IndexGovernanceService governance =
                new IndexGovernanceService(orders);

        System.out.println("\nENTERPRISE INDEX GOVERNANCE");

        for (Query query : List.of(q1, q2, q3)) {
            System.out.println("\nQuery: " + query.id());

            System.out.printf(
                "Selectivity: %.6f%n",
                new SelectivityService(orders)
                    .estimate(query)
            );

            System.out.printf(
                "Estimated rows: %.0f%n",
                new SelectivityService(orders)
                    .estimatedRows(query)
            );

            for (
                IndexEvaluation result :
                governance.recommend(query)
            ) {
                System.out.printf(
                    "%s | Covering: %s | Score: %.2f%n",
                    result.indexName(),
                    result.covering(),
                    result.score()
                );
            }
        }

        System.out.println("\nCOMPOSITE INDEX DESIGN");

        IndexDefinition suggested = governance.suggest(q1);

        System.out.println("Name: " + suggested.name());
        System.out.println("Keys: " + suggested.keyColumns());
        System.out.println(
            "Included: " + suggested.includedColumns()
        );

        System.out.println("\nWORKLOAD REPORT");

        WorkloadService workloadService =
                new WorkloadService(governance, orders);

        for (
            WorkloadReport report :
            workloadService.evaluate(List.of(q1, q2, q3))
        ) {
            System.out.printf(
                "%s | Frequency: %.0f | Rows: %.0f | "
                + "Index: %s | Score: %.2f%n",
                report.queryId(),
                report.frequency(),
                report.estimatedRows(),
                report.selectedIndex(),
                report.score()
            );
        }

        // Validate rejection of an unknown column.
        try {
            Query invalid = new Query(
                "INVALID",
                List.of(
                    new Predicate(
                        "unknown_column",
                        PredicateType.EQUALITY,
                        0.1
                    )
                ),
                Set.of("order_id"),
                List.of(),
                1
            );

            governance.recommend(invalid);

            throw new IllegalStateException(
                "Unknown column was not rejected."
            );

        } catch (OptimizationException exception) {
            System.out.println(
                "\nExpected policy rejection: "
                + exception.getMessage()
            );
        }

        System.out.println("\nAll enterprise validation checks passed.");
    }
}
