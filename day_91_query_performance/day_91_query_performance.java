import java.util.*;
import java.util.function.Predicate;
import java.util.stream.Collectors;

/**
 * Enterprise Query Performance Management System.
 *
 * Java 17 implementation with immutable telemetry records,
 * policy-driven bottleneck classification, and reporting.
 */

public class QueryPerformanceManager {

    enum Severity {
        LOW,
        MEDIUM,
        HIGH,
        CRITICAL
    }

    enum Bottleneck {
        SLOW_EXECUTION,
        HIGH_FREQUENCY,
        HIGH_TOTAL_TIME,
        HIGH_VARIANCE,
        HIGH_CPU,
        HIGH_WAIT,
        HIGH_READS,
        LARGE_RESULT_SET,
        HIGH_ERROR_RATE
    }

    enum QueryState {
        NORMAL,
        MONITORED,
        INVESTIGATION_REQUIRED,
        CRITICAL
    }

    static class PerformanceException extends RuntimeException {
        public PerformanceException(String message) {
            super(message);
        }
    }

    record QueryIdentity(
        String fingerprint,
        String database,
        String normalizedSql
    ) {
        QueryIdentity {
            Objects.requireNonNull(fingerprint);
            Objects.requireNonNull(database);
            Objects.requireNonNull(normalizedSql);

            if (fingerprint.isBlank() || database.isBlank()) {
                throw new IllegalArgumentException(
                    "Query identity fields cannot be empty"
                );
            }
        }
    }

    record QueryEvent(
        String eventId,
        QueryIdentity identity,
        double durationMs,
        double cpuMs,
        double waitMs,
        long rowsReturned,
        long logicalReads,
        long physicalReads,
        boolean failed,
        long timestamp
    ) {
        QueryEvent {
            Objects.requireNonNull(eventId);
            Objects.requireNonNull(identity);

            if (eventId.isBlank()) {
                throw new IllegalArgumentException(
                    "Event ID is required"
                );
            }

            double[] metrics = {
                durationMs,
                cpuMs,
                waitMs
            };

            for (double metric : metrics) {
                if (!Double.isFinite(metric) || metric < 0) {
                    throw new IllegalArgumentException(
                        "Invalid execution metric"
                    );
                }
            }

            if (
                rowsReturned < 0 ||
                logicalReads < 0 ||
                physicalReads < 0
            ) {
                throw new IllegalArgumentException(
                    "Resource counters cannot be negative"
                );
            }
        }
    }

    record PerformancePolicy(
        double slowThresholdMs,
        double criticalThresholdMs,
        double totalTimeThresholdMs,
        double varianceThresholdMs,
        double cpuThresholdMs,
        double waitThresholdMs,
        long readThreshold,
        long resultThreshold,
        int frequencyThreshold,
        double errorRateThreshold,
        int minimumExecutions
    ) {
        PerformancePolicy {
            if (
                slowThresholdMs < 0 ||
                criticalThresholdMs < slowThresholdMs ||
                totalTimeThresholdMs < 0 ||
                varianceThresholdMs < 0 ||
                cpuThresholdMs < 0 ||
                waitThresholdMs < 0 ||
                readThreshold < 0 ||
                resultThreshold < 0 ||
                frequencyThreshold < 1 ||
                minimumExecutions < 1 ||
                errorRateThreshold < 0 ||
                errorRateThreshold > 1
            ) {
                throw new IllegalArgumentException(
                    "Invalid performance policy"
                );
            }
        }

        static PerformancePolicy standard() {
            return new PerformancePolicy(
                500,
                2000,
                10000,
                500,
                1000,
                500,
                100000,
                10000,
                100,
                0.05,
                2
            );
        }
    }

    record QueryStatistics(
        QueryIdentity identity,
        int executions,
        double totalTimeMs,
        double averageTimeMs,
        double medianTimeMs,
        double p95TimeMs,
        double maximumTimeMs,
        double standardDeviationMs,
        long totalRows,
        double totalCpuMs,
        double totalWaitMs,
        long totalLogicalReads,
        long totalPhysicalReads,
        long errors,
        Set<Bottleneck> bottlenecks,
        Severity severity
    ) {
        QueryStatistics {
            bottlenecks = Collections.unmodifiableSet(
                new LinkedHashSet<>(bottlenecks)
            );
        }
    }

    interface QueryRepository {
        void save(QueryEvent event);

        List<QueryEvent> findByFingerprint(String fingerprint);

        List<QueryEvent> findAll();
    }

    static class InMemoryQueryRepository
        implements QueryRepository {

        private final Map<String, List<QueryEvent>> groups =
            new HashMap<>();

        private final Set<String> eventIds = new HashSet<>();

        @Override
        public synchronized void save(QueryEvent event) {
            if (!eventIds.add(event.eventId())) {
                throw new PerformanceException(
                    "Duplicate telemetry event: " + event.eventId()
                );
            }

            groups.computeIfAbsent(
                event.identity().fingerprint(),
                key -> new ArrayList<>()
            ).add(event);
        }

        @Override
        public synchronized List<QueryEvent> findByFingerprint(
            String fingerprint
        ) {
            return List.copyOf(
                groups.getOrDefault(
                    fingerprint,
                    Collections.emptyList()
                )
            );
        }

        @Override
        public synchronized List<QueryEvent> findAll() {
            return groups.values()
                .stream()
                .flatMap(Collection::stream)
                .toList();
        }
    }

    static class QueryAnalyzer {

        private final PerformancePolicy policy;

        QueryAnalyzer(PerformancePolicy policy) {
            this.policy = Objects.requireNonNull(policy);
        }

        private double percentile(
            List<Double> values,
            double fraction
        ) {
            if (values.isEmpty()) {
                return 0;
            }

            List<Double> sorted = values.stream()
                .sorted()
                .toList();

            double position = fraction * (sorted.size() - 1);

            int lower = (int) Math.floor(position);
            int upper = (int) Math.ceil(position);

            if (lower == upper) {
                return sorted.get(lower);
            }

            double weight = position - lower;

            return sorted.get(lower) * (1 - weight)
                + sorted.get(upper) * weight;
        }

        QueryStatistics analyze(List<QueryEvent> events) {
            if (events.isEmpty()) {
                throw new PerformanceException(
                    "Cannot analyze an empty query group"
                );
            }

            QueryIdentity identity = events.get(0).identity();

            List<Double> durations = events.stream()
                .map(QueryEvent::durationMs)
                .toList();

            double total = durations.stream()
                .mapToDouble(Double::doubleValue)
                .sum();

            double average = total / events.size();

            double variance = durations.stream()
                .mapToDouble(value ->
                    Math.pow(value - average, 2)
                )
                .sum() / events.size();

            double standardDeviation = Math.sqrt(variance);

            double maximum = durations.stream()
                .mapToDouble(Double::doubleValue)
                .max()
                .orElse(0);

            long rows = events.stream()
                .mapToLong(QueryEvent::rowsReturned)
                .sum();

            double cpu = events.stream()
                .mapToDouble(QueryEvent::cpuMs)
                .sum();

            double waits = events.stream()
                .mapToDouble(QueryEvent::waitMs)
                .sum();

            long logicalReads = events.stream()
                .mapToLong(QueryEvent::logicalReads)
                .sum();

            long physicalReads = events.stream()
                .mapToLong(QueryEvent::physicalReads)
                .sum();

            long errors = events.stream()
                .filter(QueryEvent::failed)
                .count();

            Set<Bottleneck> bottlenecks =
                new LinkedHashSet<>();

            if (maximum >= policy.slowThresholdMs()) {
                bottlenecks.add(Bottleneck.SLOW_EXECUTION);
            }

            if (events.size() >= policy.frequencyThreshold()) {
                bottlenecks.add(Bottleneck.HIGH_FREQUENCY);
            }

            if (total >= policy.totalTimeThresholdMs()) {
                bottlenecks.add(Bottleneck.HIGH_TOTAL_TIME);
            }

            if (
                standardDeviation >=
                policy.varianceThresholdMs()
            ) {
                bottlenecks.add(Bottleneck.HIGH_VARIANCE);
            }

            if (cpu >= policy.cpuThresholdMs()) {
                bottlenecks.add(Bottleneck.HIGH_CPU);
            }

            if (waits >= policy.waitThresholdMs()) {
                bottlenecks.add(Bottleneck.HIGH_WAIT);
            }

            if (
                logicalReads >= policy.readThreshold() ||
                physicalReads >= policy.readThreshold() / 10
            ) {
                bottlenecks.add(Bottleneck.HIGH_READS);
            }

            if (
                rows / events.size() >=
                policy.resultThreshold()
            ) {
                bottlenecks.add(Bottleneck.LARGE_RESULT_SET);
            }

            double errorRate = (double) errors / events.size();

            if (
                errors > 0 &&
                errorRate >= policy.errorRateThreshold()
            ) {
                bottlenecks.add(Bottleneck.HIGH_ERROR_RATE);
            }

            Severity severity;

            if (maximum >= policy.criticalThresholdMs()) {
                severity = Severity.CRITICAL;
            } else if (
                maximum >= policy.slowThresholdMs() ||
                total >= policy.totalTimeThresholdMs()
            ) {
                severity = Severity.HIGH;
            } else if (!bottlenecks.isEmpty()) {
                severity = Severity.MEDIUM;
            } else {
                severity = Severity.LOW;
            }

            return new QueryStatistics(
                identity,
                events.size(),
                total,
                average,
                percentile(durations, 0.50),
                percentile(durations, 0.95),
                maximum,
                standardDeviation,
                rows,
                cpu,
                waits,
                logicalReads,
                physicalReads,
                errors,
                bottlenecks,
                severity
            );
        }
    }

    static class RecommendationPolicy {

        List<String> evaluate(
            QueryStatistics statistics,
            String sql
        ) {
            String normalized = sql.toLowerCase(
                Locale.ROOT
            );

            List<String> recommendations =
                new ArrayList<>();

            if (normalized.matches("(?s).*\\bselect\\s+\\*.*")) {
                recommendations.add(
                    "Replace SELECT * with explicit column selection."
                );
            }

            if (normalized.contains(" join ")) {
                recommendations.add(
                    "Inspect join cardinality and join-key indexes."
                );
            }

            if (normalized.contains("order by")) {
                recommendations.add(
                    "Evaluate indexes that support filtering and ordering."
                );
            }

            if (normalized.contains("offset")) {
                recommendations.add(
                    "Evaluate keyset pagination for large offsets."
                );
            }

            if (
                statistics.bottlenecks().contains(
                    Bottleneck.HIGH_FREQUENCY
                )
            ) {
                recommendations.add(
                    "Evaluate caching and batching."
                );
            }

            if (
                statistics.bottlenecks().contains(
                    Bottleneck.HIGH_VARIANCE
                )
            ) {
                recommendations.add(
                    "Investigate parameter sensitivity and data skew."
                );
            }

            if (
                statistics.bottlenecks().contains(
                    Bottleneck.HIGH_WAIT
                )
            ) {
                recommendations.add(
                    "Inspect database waits, locks, and connection contention."
                );
            }

            if (
                statistics.bottlenecks().contains(
                    Bottleneck.HIGH_READS
                )
            ) {
                recommendations.add(
                    "Investigate excessive buffer reads and access paths."
                );
            }

            if (
                statistics.bottlenecks().contains(
                    Bottleneck.LARGE_RESULT_SET
                )
            ) {
                recommendations.add(
                    "Reduce unnecessary result transfer."
                );
            }

            if (recommendations.isEmpty()) {
                recommendations.add(
                    "Continue monitoring with the existing thresholds."
                );
            }

            return List.copyOf(recommendations);
        }
    }

    static class QueryGovernanceService {

        private final QueryRepository repository;
        private final QueryAnalyzer analyzer;
        private final RecommendationPolicy recommendationPolicy;

        QueryGovernanceService(
            QueryRepository repository,
            PerformancePolicy policy
        ) {
            this.repository = repository;
            this.analyzer = new QueryAnalyzer(policy);
            this.recommendationPolicy =
                new RecommendationPolicy();
        }

        void ingest(QueryEvent event) {
            repository.save(event);
        }

        QueryStatistics analyze(String fingerprint) {
            List<QueryEvent> events =
                repository.findByFingerprint(fingerprint);

            return analyzer.analyze(events);
        }

        List<QueryStatistics> analyzeAll() {
            Map<String, List<QueryEvent>> groups =
                repository.findAll().stream()
                    .collect(Collectors.groupingBy(
                        event -> event.identity().fingerprint()
                    ));

            return groups.values().stream()
                .map(analyzer::analyze)
                .sorted(
                    Comparator.comparingDouble(
                        QueryStatistics::totalTimeMs
                    ).reversed()
                )
                .toList();
        }

        List<String> recommendations(
            QueryStatistics statistics
        ) {
            List<QueryEvent> events =
                repository.findByFingerprint(
                    statistics.identity().fingerprint()
                );

            return recommendationPolicy.evaluate(
                statistics,
                events.get(0).identity().normalizedSql()
            );
        }

        QueryState determineState(
            QueryStatistics statistics
        ) {
            return switch (statistics.severity()) {
                case LOW -> QueryState.NORMAL;
                case MEDIUM -> QueryState.MONITORED;
                case HIGH -> QueryState.INVESTIGATION_REQUIRED;
                case CRITICAL -> QueryState.CRITICAL;
            };
        }

        List<QueryEvent> findSlowExecutions(
            double threshold
        ) {
            if (threshold < 0) {
                throw new IllegalArgumentException(
                    "Threshold cannot be negative"
                );
            }

            return repository.findAll().stream()
                .filter(event ->
                    event.durationMs() >= threshold
                )
                .sorted(
                    Comparator.comparingDouble(
                        QueryEvent::durationMs
                    ).reversed()
                )
                .toList();
        }
    }

    static String fingerprint(String sql) {
        String normalized = sql
            .replaceAll("/\\*[\\s\\S]*?\\*/", " ")
            .replaceAll("--[^\\n]*", " ")
            .replaceAll("'(?:''|[^'])*'", "?")
            .replaceAll("\\b\\d+(?:\\.\\d+)?\\b", "?")
            .replaceAll("\\s+", " ")
            .trim()
            .toLowerCase(Locale.ROOT);

        try {
            byte[] hash = java.security.MessageDigest
                .getInstance("SHA-256")
                .digest(
                    normalized.getBytes(
                        java.nio.charset.StandardCharsets.UTF_8
                    )
                );

            return java.util.HexFormat.of()
                .formatHex(hash)
                .substring(0, 16);

        } catch (
            java.security.NoSuchAlgorithmException exception
        ) {
            throw new IllegalStateException(
                "SHA-256 unavailable",
                exception
            );
        }
    }

    public static void main(String[] args) {
        QueryRepository repository =
            new InMemoryQueryRepository();

        QueryGovernanceService service =
            new QueryGovernanceService(
                repository,
                PerformancePolicy.standard()
            );

        String customerSql =
            "SELECT * FROM orders WHERE customer_id = ?";

        String aggregationSql =
            "SELECT SUM(amount) FROM orders GROUP BY status";

        String reportSql =
            "SELECT * FROM orders ORDER BY created_at";

        QueryIdentity customerIdentity = new QueryIdentity(
            fingerprint(customerSql),
            "application_db",
            customerSql
        );

        QueryIdentity aggregationIdentity = new QueryIdentity(
            fingerprint(aggregationSql),
            "application_db",
            aggregationSql
        );

        QueryIdentity reportIdentity = new QueryIdentity(
            fingerprint(reportSql),
            "application_db",
            reportSql
        );

        List<QueryEvent> sampleEvents = List.of(
            new QueryEvent(
                "Q001", customerIdentity,
                650, 300, 100, 100, 15000, 500,
                false, System.currentTimeMillis()
            ),
            new QueryEvent(
                "Q002", customerIdentity,
                240, 120, 20, 100, 8000, 100,
                false, System.currentTimeMillis()
            ),
            new QueryEvent(
                "Q003", aggregationIdentity,
                2100, 1500, 400, 1000, 120000, 20000,
                false, System.currentTimeMillis()
            ),
            new QueryEvent(
                "Q004", aggregationIdentity,
                1700, 1200, 300, 1000, 110000, 18000,
                false, System.currentTimeMillis()
            ),
            new QueryEvent(
                "Q005", reportIdentity,
                2600, 1700, 600, 25000, 250000, 50000,
                true, System.currentTimeMillis()
            )
        );

        sampleEvents.forEach(service::ingest);

        System.out.println(
            "ENTERPRISE QUERY PERFORMANCE REPORT"
        );

        System.out.println(
            "====================================="
        );

        for (QueryStatistics statistics : service.analyzeAll()) {
            System.out.println(
                "\nFingerprint: " +
                statistics.identity().fingerprint()
            );

            System.out.println(
                "Severity: " + statistics.severity()
            );

            System.out.println(
                "State: " + service.determineState(statistics)
            );

            System.out.println(
                "Executions: " + statistics.executions()
            );

            System.out.printf(
                Locale.ROOT,
                "Average: %.2f ms%n",
                statistics.averageTimeMs()
            );

            System.out.printf(
                Locale.ROOT,
                "P95: %.2f ms%n",
                statistics.p95TimeMs()
            );

            System.out.printf(
                Locale.ROOT,
                "Maximum: %.2f ms%n",
                statistics.maximumTimeMs()
            );

            System.out.println(
                "Bottlenecks: " + statistics.bottlenecks()
            );

            System.out.println("Recommendations:");

            service.recommendations(statistics)
                .forEach(item ->
                    System.out.println(" - " + item)
                );
        }

        System.out.println("\nSLOW EXECUTIONS");

        service.findSlowExecutions(500)
            .forEach(event ->
                System.out.printf(
                    Locale.ROOT,
                    "%s: %.2f ms%n",
                    event.eventId(),
                    event.durationMs()
                )
            );

        System.out.println("\nVALIDATION");

        try {
            service.ingest(sampleEvents.get(0));
        } catch (PerformanceException exception) {
            System.out.println(
                "Duplicate event rejected: " +
                exception.getMessage()
            );
        }

        System.out.println(
            "Performance analysis completed."
        );
    }
}
