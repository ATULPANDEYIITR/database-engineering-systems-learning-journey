import java.util.ArrayList;
import java.util.Collections;
import java.util.EnumSet;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.stream.Collectors;

/*
 * EXPLAIN ANALYZE: Measuring Actual Query Execution
 *
 * Java 17 enterprise query-performance governance application.
 *
 * Features:
 * - Immutable execution-plan domain records
 * - Recursive plan validation
 * - Cardinality estimation analysis
 * - Buffer and temporary I/O analysis
 * - Configurable performance policies
 * - Benchmark statistics
 * - Query history and state transitions
 */

public class ExplainAnalyzeEnterprise {

    enum ExecutionNodeType {
        SEQ_SCAN,
        INDEX_SCAN,
        INDEX_ONLY_SCAN,
        BITMAP_HEAP_SCAN,
        NESTED_LOOP,
        HASH_JOIN,
        MERGE_JOIN,
        SORT,
        AGGREGATE,
        HASH_AGGREGATE
    }

    enum FindingSeverity {
        INFO,
        WARNING,
        CRITICAL
    }

    enum QueryStatus {
        REGISTERED,
        ANALYZED,
        WARNING,
        FAILED
    }

    record BufferMetrics(
        long sharedHits,
        long sharedReads,
        long sharedDirtied,
        long sharedWritten,
        long tempReads,
        long tempWrites
    ) {
        BufferMetrics {
            if (sharedHits < 0 || sharedReads < 0 ||
                sharedDirtied < 0 || sharedWritten < 0 ||
                tempReads < 0 || tempWrites < 0) {
                throw new IllegalArgumentException(
                    "Buffer counters cannot be negative."
                );
            }
        }

        long totalSharedAccesses() {
            return sharedHits + sharedReads +
                   sharedDirtied + sharedWritten;
        }
    }

    record PlanNode(
        ExecutionNodeType nodeType,
        String relation,
        String indexName,
        double startupCost,
        double totalCost,
        double estimatedRows,
        double actualStartupTimeMs,
        double actualTotalTimeMs,
        double actualRows,
        int loops,
        BufferMetrics buffers,
        List<PlanNode> children
    ) {
        PlanNode {
            Objects.requireNonNull(nodeType);
            Objects.requireNonNull(buffers);

            relation = relation == null ? "" : relation;
            indexName = indexName == null ? "" : indexName;
            children = List.copyOf(children);

            if (startupCost < 0 || totalCost < startupCost ||
                estimatedRows < 0 ||
                actualStartupTimeMs < 0 ||
                actualTotalTimeMs < 0 ||
                actualRows < 0 || loops < 0) {
                throw new IllegalArgumentException(
                    "Invalid execution-plan metrics."
                );
            }

            children.forEach(Objects::requireNonNull);
        }

        double estimationRatio() {
            if (estimatedRows == 0) {
                return actualRows == 0
                    ? 1.0
                    : Double.POSITIVE_INFINITY;
            }

            return actualRows / estimatedRows;
        }

        double totalObservedRows() {
            return actualRows * loops;
        }

        double totalObservedTimeMs() {
            return actualTotalTimeMs * loops;
        }
    }

    record QueryExecution(
        String queryId,
        double planningTimeMs,
        double executionTimeMs,
        PlanNode root
    ) {
        QueryExecution {
            if (queryId == null || queryId.isBlank()) {
                throw new IllegalArgumentException(
                    "Query identifier is required."
                );
            }

            Objects.requireNonNull(root);

            if (planningTimeMs < 0 || executionTimeMs < 0) {
                throw new IllegalArgumentException(
                    "Execution timings cannot be negative."
                );
            }
        }
    }

    record PerformancePolicy(
        double slowQueryThresholdMs,
        double cardinalityThreshold,
        double largeSequentialScanThreshold,
        long temporaryWriteThreshold,
        boolean rejectCriticalQueries
    ) {
        PerformancePolicy {
            if (slowQueryThresholdMs < 0 ||
                cardinalityThreshold <= 1 ||
                largeSequentialScanThreshold < 0 ||
                temporaryWriteThreshold < 0) {
                throw new IllegalArgumentException(
                    "Invalid performance policy."
                );
            }
        }
    }

    record Finding(
        FindingSeverity severity,
        String category,
        String message
    ) {}

    record AnalysisReport(
        String queryId,
        QueryStatus status,
        double planningTimeMs,
        double executionTimeMs,
        List<Finding> findings,
        int nodeCount
    ) {
        AnalysisReport {
            findings = List.copyOf(findings);
        }
    }

    static class QueryExecutionException extends RuntimeException {
        QueryExecutionException(String message) {
            super(message);
        }
    }

    interface PlanInspector {
        List<Finding> inspect(QueryExecution execution);
    }

    static class ExecutionPlanInspector implements PlanInspector {

        private final PerformancePolicy policy;

        ExecutionPlanInspector(PerformancePolicy policy) {
            this.policy = Objects.requireNonNull(policy);
        }

        @Override
        public List<Finding> inspect(QueryExecution execution) {
            List<Finding> findings = new ArrayList<>();

            if (execution.executionTimeMs() >
                policy.slowQueryThresholdMs()) {
                findings.add(new Finding(
                    FindingSeverity.CRITICAL,
                    "SLOW_QUERY",
                    "Execution time exceeded the configured threshold."
                ));
            }

            inspectNode(execution.root(), findings);

            return List.copyOf(findings);
        }

        private void inspectNode(
            PlanNode node,
            List<Finding> findings
        ) {
            double ratio = node.estimationRatio();

            if (ratio >= policy.cardinalityThreshold() ||
                (ratio > 0 &&
                 ratio <= 1.0 / policy.cardinalityThreshold())) {
                findings.add(new Finding(
                    FindingSeverity.WARNING,
                    "CARDINALITY_ESTIMATION",
                    node.nodeType() +
                    " has significant estimated-versus-actual row deviation."
                ));
            }

            if (node.nodeType() == ExecutionNodeType.SEQ_SCAN &&
                node.actualRows() >=
                    policy.largeSequentialScanThreshold()) {
                findings.add(new Finding(
                    FindingSeverity.WARNING,
                    "SEQUENTIAL_SCAN",
                    "Large sequential scan on " + node.relation()
                ));
            }

            if (node.buffers().tempWrites() >
                policy.temporaryWriteThreshold()) {
                findings.add(new Finding(
                    FindingSeverity.WARNING,
                    "TEMPORARY_IO",
                    "Temporary writes detected: " +
                    node.buffers().tempWrites()
                ));
            }

            if (node.buffers().sharedReads() > 0) {
                findings.add(new Finding(
                    FindingSeverity.INFO,
                    "BUFFER_READ",
                    "Shared blocks read: " +
                    node.buffers().sharedReads()
                ));
            }

            node.children().forEach(
                child -> inspectNode(child, findings)
            );
        }
    }

    static class QueryRegistry {

        private final Map<String, AnalysisReport> reports =
            new HashMap<>();

        private final Map<String, QueryStatus> statuses =
            new HashMap<>();

        void register(String queryId) {
            if (queryId == null || queryId.isBlank()) {
                throw new IllegalArgumentException(
                    "Query identifier is required."
                );
            }

            if (statuses.containsKey(queryId)) {
                throw new IllegalStateException(
                    "Query is already registered."
                );
            }

            statuses.put(queryId, QueryStatus.REGISTERED);
        }

        void update(AnalysisReport report) {
            QueryStatus current = statuses.get(report.queryId());

            if (current != QueryStatus.REGISTERED) {
                throw new IllegalStateException(
                    "Invalid query state transition."
                );
            }

            reports.put(report.queryId(), report);
            statuses.put(report.queryId(), report.status());
        }

        Optional<AnalysisReport> find(String queryId) {
            return Optional.ofNullable(reports.get(queryId));
        }

        Map<String, Long> countByStatus() {
            return statuses.values().stream()
                .collect(Collectors.groupingBy(
                    status -> status,
                    Collectors.counting()
                ));
        }
    }

    static class AnalysisService {

        private final PlanInspector inspector;
        private final QueryRegistry registry;

        AnalysisService(
            PlanInspector inspector,
            QueryRegistry registry
        ) {
            this.inspector = Objects.requireNonNull(inspector);
            this.registry = Objects.requireNonNull(registry);
        }

        AnalysisReport analyze(QueryExecution execution) {
            registry.register(execution.queryId());

            try {
                List<Finding> findings = inspector.inspect(execution);

                boolean critical = findings.stream().anyMatch(
                    finding ->
                        finding.severity() == FindingSeverity.CRITICAL
                );

                QueryStatus status = critical
                    ? QueryStatus.FAILED
                    : findings.isEmpty()
                        ? QueryStatus.ANALYZED
                        : QueryStatus.WARNING;

                AnalysisReport report = new AnalysisReport(
                    execution.queryId(),
                    status,
                    execution.planningTimeMs(),
                    execution.executionTimeMs(),
                    findings,
                    countNodes(execution.root())
                );

                registry.update(report);

                return report;

            } catch (RuntimeException exception) {
                throw new QueryExecutionException(
                    "Analysis failed for " + execution.queryId() +
                    ": " + exception.getMessage()
                );
            }
        }

        private int countNodes(PlanNode node) {
            return 1 + node.children().stream()
                .mapToInt(this::countNodes)
                .sum();
        }
    }

    static class BenchmarkService {

        record Statistics(
            int samples,
            double minimum,
            double maximum,
            double mean,
            double median,
            double p95
        ) {}

        static Statistics summarize(List<Double> measurements) {
            if (measurements == null || measurements.isEmpty()) {
                throw new IllegalArgumentException(
                    "Benchmark measurements are required."
                );
            }

            if (measurements.stream().anyMatch(
                value -> value == null ||
                    !Double.isFinite(value) || value < 0
            )) {
                throw new IllegalArgumentException(
                    "Invalid benchmark sample."
                );
            }

            List<Double> sorted = new ArrayList<>(measurements);
            Collections.sort(sorted);

            double mean = sorted.stream()
                .mapToDouble(Double::doubleValue)
                .average()
                .orElseThrow();

            int size = sorted.size();
            double median = size % 2 == 0
                ? (sorted.get(size / 2 - 1) +
                   sorted.get(size / 2)) / 2
                : sorted.get(size / 2);

            int p95Index = Math.max(
                0,
                (int) Math.ceil(0.95 * size) - 1
            );

            return new Statistics(
                size,
                sorted.getFirst(),
                sorted.getLast(),
                mean,
                median,
                sorted.get(p95Index)
            );
        }

        static double improvementPercent(
            Statistics before,
            Statistics after
        ) {
            if (before.median() == 0) {
                return 0;
            }

            return (
                (before.median() - after.median())
                / before.median()
            ) * 100;
        }
    }

    private static PlanNode createSamplePlan() {
        PlanNode customerScan = new PlanNode(
            ExecutionNodeType.SEQ_SCAN,
            "customers",
            "",
            0,
            30,
            1000,
            0.02,
            0.8,
            1000,
            1,
            new BufferMetrics(20, 0, 0, 0, 0, 0),
            List.of()
        );

        PlanNode orderScan = new PlanNode(
            ExecutionNodeType.INDEX_SCAN,
            "orders",
            "idx_orders_customer",
            0.42,
            100,
            100,
            0.03,
            2.4,
            900,
            1,
            new BufferMetrics(40, 5, 0, 0, 0, 0),
            List.of()
        );

        return new PlanNode(
            ExecutionNodeType.HASH_JOIN,
            "",
            "",
            15,
            180,
            500,
            0.5,
            3.2,
            900,
            1,
            new BufferMetrics(60, 5, 0, 0, 0, 0),
            List.of(customerScan, orderScan)
        );
    }

    private static void printReport(AnalysisReport report) {
        System.out.println("\nQUERY: " + report.queryId());
        System.out.println("Status: " + report.status());
        System.out.printf(
            "Planning time: %.3f ms%n",
            report.planningTimeMs()
        );
        System.out.printf(
            "Execution time: %.3f ms%n",
            report.executionTimeMs()
        );
        System.out.println("Plan nodes: " + report.nodeCount());

        System.out.println("\nFINDINGS");

        if (report.findings().isEmpty()) {
            System.out.println("No policy violations.");
        }

        report.findings().forEach(finding ->
            System.out.printf(
                "[%s] %s: %s%n",
                finding.severity(),
                finding.category(),
                finding.message()
            )
        );
    }

    public static void main(String[] args) {
        PerformancePolicy policy = new PerformancePolicy(
            100,
            10,
            10000,
            0,
            false
        );

        QueryRegistry registry = new QueryRegistry();

        PlanInspector inspector =
            new ExecutionPlanInspector(policy);

        AnalysisService service =
            new AnalysisService(inspector, registry);

        QueryExecution execution = new QueryExecution(
            "customer_order_report",
            0.42,
            3.65,
            createSamplePlan()
        );

        AnalysisReport report = service.analyze(execution);
        printReport(report);

        System.out.println("\nBENCHMARK COMPARISON");

        BenchmarkService.Statistics before =
            BenchmarkService.summarize(
                List.of(18.2, 17.8, 19.1, 18.5, 18.0)
            );

        BenchmarkService.Statistics after =
            BenchmarkService.summarize(
                List.of(4.2, 4.0, 4.5, 4.1, 4.3)
            );

        System.out.printf(
            "Before median: %.3f ms%n",
            before.median()
        );

        System.out.printf(
            "After median: %.3f ms%n",
            after.median()
        );

        System.out.printf(
            "Median improvement: %.2f%%%n",
            BenchmarkService.improvementPercent(before, after)
        );

        System.out.println("\nQUERY REGISTRY");

        registry.countByStatus().forEach(
            (status, count) ->
                System.out.println(status + ": " + count)
        );

        if (registry.find("customer_order_report").isEmpty()) {
            throw new IllegalStateException(
                "Registry validation failed."
            );
        }

        System.out.println("\nAll enterprise validations passed.");
    }
}
