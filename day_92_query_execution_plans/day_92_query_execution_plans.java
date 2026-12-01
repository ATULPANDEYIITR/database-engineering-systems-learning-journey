import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.EnumMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.OptionalDouble;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Collectors;

/*
 * Reading Query Execution Plans
 *
 * Java 17 enterprise execution-plan analysis application.
 *
 * Features:
 * - Immutable domain records
 * - Explicit execution-plan state modeling
 * - Configurable diagnostic policies
 * - Recursive plan validation
 * - Iterative tree traversal
 * - Cardinality estimation analysis
 * - Scan, join and sort evaluation
 * - Concurrent plan snapshot storage
 * - Before-and-after plan comparison
 * - Custom exception handling
 */

public class QueryPlanAnalyzer {

    enum Severity {
        INFO,
        WARNING,
        CRITICAL
    }

    enum NodeType {
        SEQ_SCAN,
        INDEX_SCAN,
        INDEX_ONLY_SCAN,
        NESTED_LOOP,
        HASH_JOIN,
        MERGE_JOIN,
        HASH,
        SORT,
        AGGREGATE,
        OTHER
    }

    enum SortStorage {
        NONE,
        MEMORY,
        DISK
    }

    enum SnapshotState {
        ANALYZED,
        STORED,
        REJECTED
    }

    record Metrics(
        double startupCost,
        double totalCost,
        double estimatedRows,
        OptionalDouble actualRows,
        OptionalDouble loops,
        OptionalDouble executionTime,
        long sharedReads,
        long sharedHits,
        long temporaryWrites,
        SortStorage sortStorage
    ) {
        Metrics {
            if (
                !Double.isFinite(startupCost) ||
                !Double.isFinite(totalCost) ||
                !Double.isFinite(estimatedRows) ||
                startupCost < 0 ||
                totalCost < 0 ||
                estimatedRows < 0
            ) {
                throw new IllegalArgumentException(
                    "Invalid estimated metrics."
                );
            }

            Objects.requireNonNull(actualRows);
            Objects.requireNonNull(loops);
            Objects.requireNonNull(executionTime);
            Objects.requireNonNull(sortStorage);

            if (actualRows.isPresent() && loops.isEmpty()) {
                throw new IllegalArgumentException(
                    "Actual rows require loop count."
                );
            }

            if (
                actualRows.isPresent() &&
                (
                    !Double.isFinite(actualRows.getAsDouble()) ||
                    actualRows.getAsDouble() < 0
                )
            ) {
                throw new IllegalArgumentException("Invalid actual rows.");
            }

            if (
                loops.isPresent() &&
                (
                    !Double.isFinite(loops.getAsDouble()) ||
                    loops.getAsDouble() < 0
                )
            ) {
                throw new IllegalArgumentException("Invalid loop count.");
            }

            if (
                sharedReads < 0 ||
                sharedHits < 0 ||
                temporaryWrites < 0
            ) {
                throw new IllegalArgumentException("Invalid buffer metrics.");
            }
        }

        double cardinalityError() {
            if (actualRows.isEmpty()) {
                return Double.NaN;
            }

            double estimated = estimatedRows;
            double actual = actualRows.getAsDouble();

            if (estimated == 0 && actual == 0) return 1.0;
            if (estimated == 0 || actual == 0) {
                return Double.POSITIVE_INFINITY;
            }

            return Math.max(
                estimated / actual,
                actual / estimated
            );
        }

        double actualTotalRows() {
            if (actualRows.isEmpty()) return 0;
            return actualRows.getAsDouble()
                * loops.orElse(1.0);
        }
    }

    record PlanNode(
        NodeType type,
        String relation,
        String indexName,
        Metrics metrics,
        List<PlanNode> children
    ) {
        PlanNode {
            Objects.requireNonNull(type);
            Objects.requireNonNull(metrics);

            relation = relation == null ? "" : relation;
            indexName = indexName == null ? "" : indexName;

            children = List.copyOf(children);
        }
    }

    record Finding(
        Severity severity,
        String category,
        String message,
        NodeType nodeType,
        String relation
    ) {}

    record AnalysisPolicy(
        double cardinalityThreshold,
        double nestedLoopThreshold,
        double largeScanThreshold
    ) {
        AnalysisPolicy {
            if (
                cardinalityThreshold <= 1 ||
                nestedLoopThreshold < 1 ||
                largeScanThreshold < 0
            ) {
                throw new IllegalArgumentException(
                    "Invalid analysis policy."
                );
            }
        }
    }

    record PlanReport(
        long snapshotId,
        String repository,
        String rootNode,
        int nodeCount,
        double totalCost,
        double executionTime,
        List<Finding> findings,
        SnapshotState state
    ) {
        PlanReport {
            findings = List.copyOf(findings);
            Objects.requireNonNull(state);
        }
    }

    record Comparison(
        double costDifference,
        double executionTimeDifference,
        int nodeDifference
    ) {}

    static class PlanException extends RuntimeException {
        PlanException(String message) {
            super(message);
        }
    }

    static class PolicyConflictException extends RuntimeException {
        PolicyConflictException(String message) {
            super(message);
        }
    }

    interface DiagnosticRule {
        Optional<Finding> evaluate(PlanNode node);
    }

    static class PlanValidator {

        static void validate(PlanNode root) {
            Objects.requireNonNull(root, "Root plan is required.");

            Deque<PlanNode> stack = new ArrayDeque<>();
            Deque<Integer> depths = new ArrayDeque<>();

            stack.push(root);
            depths.push(0);

            int visited = 0;

            while (!stack.isEmpty()) {
                PlanNode node = stack.pop();
                int depth = depths.pop();

                if (++visited > 100000) {
                    throw new PlanException(
                        "Plan contains too many nodes."
                    );
                }

                if (depth > 200) {
                    throw new PlanException(
                        "Maximum plan depth exceeded."
                    );
                }

                for (PlanNode child : node.children()) {
                    stack.push(child);
                    depths.push(depth + 1);
                }
            }
        }
    }

    static class RuleRegistry {

        private final Map<NodeType, DiagnosticRule> rules =
            new EnumMap<>(NodeType.class);

        RuleRegistry(AnalysisPolicy policy) {
            rules.put(NodeType.SEQ_SCAN, node ->
                Optional.of(new Finding(
                    node.metrics().estimatedRows()
                        > policy.largeScanThreshold()
                        ? Severity.WARNING
                        : Severity.INFO,
                    "SEQUENTIAL_SCAN",
                    "Sequential relation scan detected. "
                        + "Evaluate table size and predicate selectivity.",
                    node.type(),
                    node.relation()
                ))
            );

            rules.put(NodeType.INDEX_SCAN, node ->
                Optional.of(new Finding(
                    Severity.INFO,
                    "INDEX_SCAN",
                    "Index-based retrieval detected.",
                    node.type(),
                    node.relation()
                ))
            );

            rules.put(NodeType.INDEX_ONLY_SCAN, node ->
                Optional.of(new Finding(
                    Severity.INFO,
                    "INDEX_ONLY_SCAN",
                    "Index-only retrieval detected. "
                        + "Visibility-map effectiveness remains relevant.",
                    node.type(),
                    node.relation()
                ))
            );

            rules.put(NodeType.HASH_JOIN, node ->
                Optional.of(joinFinding(node))
            );

            rules.put(NodeType.MERGE_JOIN, node ->
                Optional.of(joinFinding(node))
            );

            rules.put(NodeType.NESTED_LOOP, node ->
                nestedLoopFinding(node, policy)
            );

            rules.put(NodeType.SORT, node ->
                Optional.of(new Finding(
                    node.metrics().sortStorage() == SortStorage.DISK
                        ? Severity.WARNING
                        : Severity.INFO,
                    "SORT_OPERATION",
                    "Sort storage: " + node.metrics().sortStorage(),
                    node.type(),
                    node.relation()
                ))
            );
        }

        private static Finding joinFinding(PlanNode node) {
            return new Finding(
                Severity.INFO,
                "JOIN_ALGORITHM",
                "Selected join: " + node.type(),
                node.type(),
                node.relation()
            );
        }

        private static Optional<Finding> nestedLoopFinding(
            PlanNode node,
            AnalysisPolicy policy
        ) {
            if (node.children().size() < 2) {
                return Optional.empty();
            }

            PlanNode outer = node.children().get(0);
            PlanNode inner = node.children().get(1);

            if (
                outer.metrics().actualRows().isEmpty() ||
                inner.metrics().actualRows().isEmpty()
            ) {
                return Optional.empty();
            }

            double work =
                outer.metrics().actualTotalRows()
                * Math.max(inner.metrics().actualTotalRows(), 1);

            if (work < policy.nestedLoopThreshold()) {
                return Optional.empty();
            }

            return Optional.of(new Finding(
                Severity.WARNING,
                "NESTED_LOOP_WORKLOAD",
                "Potentially expensive nested-loop workload: " + work,
                node.type(),
                node.relation()
            ));
        }
    }

    static class PlanAnalysisService {

        private final AnalysisPolicy policy;
        private final RuleRegistry registry;

        PlanAnalysisService(AnalysisPolicy policy) {
            this.policy = policy;
            this.registry = new RuleRegistry(policy);
        }

        PlanReport analyze(
            long snapshotId,
            String repository,
            PlanNode root,
            double executionTime
        ) {
            if (
                repository == null ||
                !repository.matches("[a-zA-Z0-9_.-]{1,100}")
            ) {
                throw new PlanException("Invalid repository identifier.");
            }

            if (
                !Double.isFinite(executionTime) ||
                executionTime < 0
            ) {
                throw new PlanException("Invalid execution time.");
            }

            PlanValidator.validate(root);

            List<Finding> findings = new ArrayList<>();
            Deque<PlanNode> stack = new ArrayDeque<>();

            stack.push(root);

            int nodeCount = 0;

            while (!stack.isEmpty()) {
                PlanNode node = stack.pop();
                nodeCount++;

                registry.rules.getOrDefault(
                    node.type(),
                    ignored -> Optional.empty()
                ).evaluate(node).ifPresent(findings::add);

                double error = node.metrics().cardinalityError();

                if (
                    !Double.isNaN(error) &&
                    error >= policy.cardinalityThreshold()
                ) {
                    findings.add(new Finding(
                        Severity.CRITICAL,
                        "CARDINALITY_MISMATCH",
                        "Estimated and actual rows differ by factor "
                            + error + ".",
                        node.type(),
                        node.relation()
                    ));
                }

                if (
                    node.metrics().temporaryWrites() > 0 ||
                    node.metrics().sortStorage() == SortStorage.DISK
                ) {
                    findings.add(new Finding(
                        Severity.WARNING,
                        "DISK_SPILL",
                        "Temporary disk usage detected. "
                            + "Investigate sort/hash memory pressure.",
                        node.type(),
                        node.relation()
                    ));
                }

                if (node.metrics().sharedReads() > 0) {
                    findings.add(new Finding(
                        Severity.INFO,
                        "PHYSICAL_READS",
                        "Shared reads: "
                            + node.metrics().sharedReads(),
                        node.type(),
                        node.relation()
                    ));
                }

                for (PlanNode child : node.children()) {
                    stack.push(child);
                }
            }

            return new PlanReport(
                snapshotId,
                repository,
                root.type().name(),
                nodeCount,
                root.metrics().totalCost(),
                executionTime,
                findings,
                SnapshotState.ANALYZED
            );
        }
    }

    static class SnapshotRepository {

        private final ConcurrentHashMap<Long, PlanReport> snapshots =
            new ConcurrentHashMap<>();

        private final AtomicLong sequence = new AtomicLong(1000);

        long nextId() {
            return sequence.incrementAndGet();
        }

        void store(PlanReport report) {
            if (report.state() != SnapshotState.ANALYZED) {
                throw new PolicyConflictException(
                    "Only analyzed snapshots can be stored."
                );
            }

            PlanReport stored = new PlanReport(
                report.snapshotId(),
                report.repository(),
                report.rootNode(),
                report.nodeCount(),
                report.totalCost(),
                report.executionTime(),
                report.findings(),
                SnapshotState.STORED
            );

            if (
                snapshots.putIfAbsent(
                    stored.snapshotId(),
                    stored
                ) != null
            ) {
                throw new PolicyConflictException(
                    "Snapshot identifier already exists."
                );
            }
        }

        PlanReport get(long id) {
            PlanReport report = snapshots.get(id);

            if (report == null) {
                throw new PlanException("Snapshot not found: " + id);
            }

            return report;
        }

        Comparison compare(long baselineId, long candidateId) {
            PlanReport baseline = get(baselineId);
            PlanReport candidate = get(candidateId);

            if (!baseline.repository().equals(candidate.repository())) {
                throw new PolicyConflictException(
                    "Cannot compare different repositories."
                );
            }

            return new Comparison(
                candidate.totalCost() - baseline.totalCost(),
                candidate.executionTime() - baseline.executionTime(),
                candidate.nodeCount() - baseline.nodeCount()
            );
        }
    }

    static Metrics metrics(
        double cost,
        double estimatedRows,
        Double actualRows,
        long reads,
        long temporaryWrites,
        SortStorage sortStorage
    ) {
        return new Metrics(
            0,
            cost,
            estimatedRows,
            actualRows == null
                ? OptionalDouble.empty()
                : OptionalDouble.of(actualRows),
            actualRows == null
                ? OptionalDouble.empty()
                : OptionalDouble.of(1),
            OptionalDouble.empty(),
            reads,
            0,
            temporaryWrites,
            sortStorage
        );
    }

    static PlanNode samplePlan() {
        PlanNode orders = new PlanNode(
            NodeType.SEQ_SCAN,
            "orders",
            "",
            metrics(500, 100000, 120000.0, 300, 0, SortStorage.NONE),
            List.of()
        );

        PlanNode customers = new PlanNode(
            NodeType.SEQ_SCAN,
            "customers",
            "",
            metrics(80, 5000, 4800.0, 20, 0, SortStorage.NONE),
            List.of()
        );

        PlanNode hash = new PlanNode(
            NodeType.HASH,
            "",
            "",
            metrics(80, 5000, 4800.0, 0, 0, SortStorage.NONE),
            List.of(customers)
        );

        return new PlanNode(
            NodeType.HASH_JOIN,
            "",
            "",
            metrics(850, 5000, 4800.0, 0, 0, SortStorage.NONE),
            List.of(orders, hash)
        );
    }

    static void display(PlanReport report) {
        System.out.println("\nENTERPRISE QUERY PLAN REPORT");
        System.out.println("=".repeat(65));

        System.out.println("Snapshot: " + report.snapshotId());
        System.out.println("Repository: " + report.repository());
        System.out.println("Root node: " + report.rootNode());
        System.out.println("Plan nodes: " + report.nodeCount());
        System.out.println("Estimated cost: " + report.totalCost());
        System.out.println("Execution time: " + report.executionTime());

        System.out.println("\nFINDINGS");

        report.findings().forEach(finding ->
            System.out.println(
                "[" + finding.severity() + "] "
                    + finding.category() + ": "
                    + finding.message()
            )
        );
    }

    static void runTests() {
        AnalysisPolicy policy = new AnalysisPolicy(
            10,
            10000,
            1000
        );

        PlanAnalysisService service =
            new PlanAnalysisService(policy);

        SnapshotRepository repository = new SnapshotRepository();

        long firstId = repository.nextId();

        PlanReport first = service.analyze(
            firstId,
            "enterprise_orders",
            samplePlan(),
            18.5
        );

        repository.store(first);

        if (first.nodeCount() != 4) {
            throw new AssertionError("Node count mismatch.");
        }

        if (
            first.findings().stream().noneMatch(
                f -> f.category().equals("SEQUENTIAL_SCAN")
            )
        ) {
            throw new AssertionError("Sequential scan not detected.");
        }

        PlanReport candidate = service.analyze(
            repository.nextId(),
            "enterprise_orders",
            new PlanNode(
                NodeType.INDEX_SCAN,
                "orders",
                "idx_orders_customer",
                metrics(650, 5000, 4800.0, 10, 0, SortStorage.NONE),
                List.of()
            ),
            12.0
        );

        repository.store(candidate);

        Comparison comparison = repository.compare(
            first.snapshotId(),
            candidate.snapshotId()
        );

        if (comparison.executionTimeDifference() != -6.5) {
            throw new AssertionError("Comparison failed.");
        }

        try {
            repository.compare(
                first.snapshotId(),
                999999
            );

            throw new AssertionError("Missing snapshot accepted.");
        } catch (PlanException expected) {
            // Expected failure.
        }

        System.out.println("All Java 17 tests passed.");
    }

    public static void main(String[] args) {
        try {
            if (
                args.length > 0 &&
                args[0].equals("--test")
            ) {
                runTests();
                return;
            }

            AnalysisPolicy policy = new AnalysisPolicy(
                10,
                10000,
                1000
            );

            PlanAnalysisService service =
                new PlanAnalysisService(policy);

            SnapshotRepository repository =
                new SnapshotRepository();

            long id = repository.nextId();

            PlanReport report = service.analyze(
                id,
                "enterprise_orders",
                samplePlan(),
                18.5
            );

            repository.store(report);

            display(repository.get(id));

        } catch (RuntimeException exception) {
            System.err.println(
                "Plan analysis failed: " + exception.getMessage()
            );

            System.exit(1);
        }
    }
}
