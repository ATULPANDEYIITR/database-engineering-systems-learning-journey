import java.time.Instant;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Collectors;

/**
 * Enterprise database statistics and query planning model.
 *
 * Java 17
 * No third-party dependencies.
 */
public class StatisticsEnterprise {

    enum HistogramStrategy {
        EQUI_WIDTH,
        EQUI_DEPTH
    }

    enum AccessPath {
        SEQUENTIAL_SCAN,
        INDEX_SCAN
    }

    enum StatisticsState {
        CURRENT,
        STALE,
        ANALYZING
    }

    static final class StatisticsException extends RuntimeException {
        StatisticsException(String message) {
            super(message);
        }
    }

    record Bucket(double lower, double upper, long frequency) {
        Bucket {
            if (!Double.isFinite(lower) || !Double.isFinite(upper)
                    || lower > upper || frequency < 0) {
                throw new StatisticsException("Invalid histogram bucket.");
            }
        }
    }

    record CostConfiguration(
            double sequentialCost,
            double indexLookupCost,
            double tupleCost
    ) {
        CostConfiguration {
            if (sequentialCost < 0
                    || indexLookupCost < 0
                    || tupleCost < 0) {
                throw new StatisticsException("Invalid cost configuration.");
            }
        }
    }

    record QueryPlan(
            String relation,
            String predicate,
            AccessPath accessPath,
            double estimatedRows,
            double estimatedCost,
            double sequentialAlternative,
            double indexAlternative
    ) {}

    record JoinEstimate(
            String leftRelation,
            String rightRelation,
            double estimatedRows,
            double estimatedSelectivity
    ) {}

    static final class ColumnStatistics {
        private final String columnName;
        private final long rowCount;
        private final long nullCount;
        private final long distinctCount;
        private final List<Bucket> histogram;
        private final Map<Double, Long> mostCommonValues;
        private final Double minimum;
        private final Double maximum;
        private final Instant analyzedAt;

        ColumnStatistics(
                String columnName,
                long rowCount,
                long nullCount,
                long distinctCount,
                List<Bucket> histogram,
                Map<Double, Long> mostCommonValues,
                Double minimum,
                Double maximum
        ) {
            this.columnName = Objects.requireNonNull(columnName);
            this.rowCount = rowCount;
            this.nullCount = nullCount;
            this.distinctCount = distinctCount;
            this.histogram = List.copyOf(histogram);
            this.mostCommonValues = Map.copyOf(mostCommonValues);
            this.minimum = minimum;
            this.maximum = maximum;
            this.analyzedAt = Instant.now();

            validate();
        }

        private void validate() {
            if (columnName.isBlank()
                    || rowCount < 0
                    || nullCount < 0
                    || nullCount > rowCount
                    || distinctCount < 0
                    || distinctCount > nonNullCount()) {
                throw new StatisticsException("Invalid column statistics.");
            }

            long histogramRows = histogram.stream()
                    .mapToLong(Bucket::frequency)
                    .sum();

            if (histogramRows != nonNullCount()) {
                throw new StatisticsException("Histogram count mismatch.");
            }

            for (long frequency : mostCommonValues.values()) {
                if (frequency <= 0) {
                    throw new StatisticsException("Invalid MCV frequency.");
                }
            }
        }

        long nonNullCount() {
            return rowCount - nullCount;
        }

        double nullFraction() {
            return rowCount == 0 ? 0.0 : (double) nullCount / rowCount;
        }

        long getRowCount() {
            return rowCount;
        }

        long getDistinctCount() {
            return distinctCount;
        }

        String getColumnName() {
            return columnName;
        }

        Instant getAnalyzedAt() {
            return analyzedAt;
        }

        List<Bucket> getHistogram() {
            return histogram;
        }

        Map<Double, Long> getMostCommonValues() {
            return mostCommonValues;
        }

        Double getMinimum() {
            return minimum;
        }

        Double getMaximum() {
            return maximum;
        }
    }

    static final class StatisticsCollector {

        static ColumnStatistics collect(
                String column,
                List<Double> input,
                int bucketCount,
                int mcvLimit,
                HistogramStrategy strategy
        ) {
            if (bucketCount <= 0 || mcvLimit < 0) {
                throw new StatisticsException("Invalid collection settings.");
            }

            long nullCount = input.stream().filter(Objects::isNull).count();

            List<Double> values = input.stream()
                    .filter(Objects::nonNull)
                    .peek(value -> {
                        if (!Double.isFinite(value)) {
                            throw new StatisticsException(
                                    "Non-finite column value."
                            );
                        }
                    })
                    .sorted()
                    .toList();

            Map<Double, Long> frequencies = values.stream()
                    .collect(Collectors.groupingBy(
                            value -> value,
                            Collectors.counting()
                    ));

            Map<Double, Long> mcvs = frequencies.entrySet().stream()
                    .sorted(
                            Map.Entry.<Double, Long>comparingByValue()
                                    .reversed()
                    )
                    .limit(mcvLimit)
                    .collect(Collectors.toMap(
                            Map.Entry::getKey,
                            Map.Entry::getValue,
                            (a, b) -> a,
                            java.util.LinkedHashMap::new
                    ));

            List<Bucket> buckets = strategy == HistogramStrategy.EQUI_DEPTH
                    ? equalDepth(values, bucketCount)
                    : equalWidth(values, bucketCount);

            return new ColumnStatistics(
                    column,
                    input.size(),
                    nullCount,
                    frequencies.size(),
                    buckets,
                    mcvs,
                    values.isEmpty() ? null : values.get(0),
                    values.isEmpty() ? null : values.get(values.size() - 1)
            );
        }

        private static List<Bucket> equalDepth(
                List<Double> values,
                int bucketCount
        ) {
            List<Bucket> result = new ArrayList<>();
            int n = values.size();

            for (int i = 0; i < bucketCount; i++) {
                int start = i * n / bucketCount;
                int end = (i + 1) * n / bucketCount;

                if (start == end) continue;

                result.add(new Bucket(
                        values.get(start),
                        values.get(end - 1),
                        end - start
                ));
            }

            return result;
        }

        private static List<Bucket> equalWidth(
                List<Double> values,
                int bucketCount
        ) {
            if (values.isEmpty()) return List.of();

            double minimum = values.get(0);
            double maximum = values.get(values.size() - 1);

            if (minimum == maximum) {
                return List.of(
                        new Bucket(minimum, maximum, values.size())
                );
            }

            double width = (maximum - minimum) / bucketCount;
            long[] counts = new long[bucketCount];

            for (double value : values) {
                int index = Math.min(
                        (int) ((value - minimum) / width),
                        bucketCount - 1
                );

                counts[index]++;
            }

            List<Bucket> result = new ArrayList<>();

            for (int i = 0; i < bucketCount; i++) {
                if (counts[i] == 0) continue;

                result.add(new Bucket(
                        minimum + i * width,
                        minimum + (i + 1) * width,
                        counts[i]
                ));
            }

            return result;
        }
    }

    static final class Relation {
        private final String name;
        private final long rowCount;
        private final Map<String, ColumnStatistics> columns;

        Relation(
                String name,
                long rowCount,
                Map<String, ColumnStatistics> columns
        ) {
            if (name == null || name.isBlank() || rowCount < 0) {
                throw new StatisticsException("Invalid relation.");
            }

            this.name = name;
            this.rowCount = rowCount;
            this.columns = Map.copyOf(columns);

            for (ColumnStatistics stats : columns.values()) {
                if (stats.getRowCount() != rowCount) {
                    throw new StatisticsException(
                            "Column and relation counts differ."
                    );
                }
            }
        }

        String name() {
            return name;
        }

        long rowCount() {
            return rowCount;
        }

        ColumnStatistics column(String name) {
            ColumnStatistics stats = columns.get(name);

            if (stats == null) {
                throw new StatisticsException("Unknown column: " + name);
            }

            return stats;
        }
    }

    static final class CardinalityService {

        double equality(ColumnStatistics stats, double value) {
            if (stats.nonNullCount() == 0) return 0;

            Long mcv = stats.getMostCommonValues().get(value);

            if (mcv != null) return mcv;

            long mcvRows = stats.getMostCommonValues().values()
                    .stream()
                    .mapToLong(Long::longValue)
                    .sum();

            long remainingRows = stats.nonNullCount() - mcvRows;

            long remainingNDV = Math.max(
                    1,
                    stats.getDistinctCount()
                            - stats.getMostCommonValues().size()
            );

            return Math.min(
                    stats.getRowCount(),
                    (double) remainingRows / remainingNDV
            );
        }

        double range(
                ColumnStatistics stats,
                Double lower,
                Double upper
        ) {
            if (lower != null && upper != null && lower > upper) {
                throw new StatisticsException("Invalid range boundaries.");
            }

            if (stats.getRowCount() == 0) return 0;

            double estimated = 0;

            for (Bucket bucket : stats.getHistogram()) {
                if (lower != null && bucket.upper() < lower) continue;
                if (upper != null && bucket.lower() > upper) continue;

                if (bucket.lower() == bucket.upper()) {
                    estimated += bucket.frequency();
                    continue;
                }

                double lo = lower == null
                        ? bucket.lower()
                        : Math.max(bucket.lower(), lower);

                double hi = upper == null
                        ? bucket.upper()
                        : Math.min(bucket.upper(), upper);

                double fraction = Math.max(
                        0,
                        Math.min(
                                1,
                                (hi - lo) /
                                        (bucket.upper() - bucket.lower())
                        )
                );

                estimated += bucket.frequency() * fraction;
            }

            return Math.min(
                    1,
                    Math.max(0, estimated / stats.getRowCount())
            );
        }

        JoinEstimate join(
                Relation left,
                Relation right,
                String leftColumn,
                String rightColumn
        ) {
            long leftNDV = left.column(leftColumn).getDistinctCount();
            long rightNDV = right.column(rightColumn).getDistinctCount();

            if (leftNDV == 0 || rightNDV == 0) {
                return new JoinEstimate(
                        left.name(),
                        right.name(),
                        0,
                        0
                );
            }

            double rows = (double) left.rowCount() * right.rowCount()
                    / Math.max(leftNDV, rightNDV);

            double maximumRows = (double) left.rowCount() * right.rowCount();

            return new JoinEstimate(
                    left.name(),
                    right.name(),
                    Math.min(rows, maximumRows),
                    rows / maximumRows
            );
        }

        double qError(double estimated, double actual) {
            if (estimated < 0 || actual < 0) {
                throw new StatisticsException("Negative cardinality.");
            }

            if (estimated == 0 && actual == 0) return 1;

            return Math.max(estimated, actual)
                    / Math.max(1, Math.min(estimated, actual));
        }
    }

    static final class QueryPlanningService {
        private final CostConfiguration costs;
        private final CardinalityService cardinality;

        QueryPlanningService(
                CostConfiguration costs,
                CardinalityService cardinality
        ) {
            this.costs = costs;
            this.cardinality = cardinality;
        }

        QueryPlan planEquality(
                Relation relation,
                String column,
                double value,
                boolean indexAvailable
        ) {
            double estimatedRows = cardinality.equality(
                    relation.column(column),
                    value
            );

            double sequential = relation.rowCount()
                    * costs.sequentialCost();

            double index = costs.indexLookupCost()
                    + estimatedRows * costs.tupleCost();

            boolean useIndex = indexAvailable && index < sequential;

            return new QueryPlan(
                    relation.name(),
                    column + " = " + value,
                    useIndex
                            ? AccessPath.INDEX_SCAN
                            : AccessPath.SEQUENTIAL_SCAN,
                    estimatedRows,
                    useIndex ? index : sequential,
                    sequential,
                    index
            );
        }
    }

    static final class StatisticsRegistry {

        private static final class TableState {
            long rows;
            long modifications;
            long version = 1;
            long analyzedVersion = 1;
            StatisticsState state = StatisticsState.CURRENT;

            TableState(long rows) {
                this.rows = rows;
            }
        }

        private final Map<String, TableState> tables = new HashMap<>();
        private final long analyzeThreshold;
        private final AtomicLong analyzeOperations = new AtomicLong();

        StatisticsRegistry(long analyzeThreshold) {
            if (analyzeThreshold <= 0) {
                throw new StatisticsException("Invalid threshold.");
            }

            this.analyzeThreshold = analyzeThreshold;
        }

        synchronized void register(String name, long rows) {
            if (name == null || name.isBlank() || rows < 0
                    || tables.containsKey(name)) {
                throw new StatisticsException("Invalid table registration.");
            }

            tables.put(name, new TableState(rows));
        }

        synchronized void modify(String name, long count) {
            TableState table = get(name);

            if (count <= 0) {
                throw new StatisticsException("Invalid modification count.");
            }

            table.rows += count;
            table.modifications += count;
            table.version++;
            table.state = StatisticsState.STALE;
        }

        synchronized boolean needsAnalyze(String name) {
            return get(name).modifications >= analyzeThreshold;
        }

        CompletableFuture<Void> analyzeAsync(String name) {
            long version;

            synchronized (this) {
                TableState table = get(name);
                table.state = StatisticsState.ANALYZING;
                version = table.version;
            }

            return CompletableFuture.runAsync(() -> {
                synchronized (StatisticsRegistry.this) {
                    TableState table = get(name);

                    // Prevent an older collection from overwriting newer state.
                    if (table.version != version) {
                        table.state = StatisticsState.STALE;
                        throw new CompletionException(
                                new StatisticsException(
                                        "Concurrent modification detected."
                                )
                        );
                    }

                    table.analyzedVersion = version;
                    table.modifications = 0;
                    table.state = StatisticsState.CURRENT;
                    analyzeOperations.incrementAndGet();
                }
            });
        }

        synchronized StatisticsState state(String name) {
            return get(name).state;
        }

        synchronized long rowCount(String name) {
            return get(name).rows;
        }

        long analyzeOperations() {
            return analyzeOperations.get();
        }

        private TableState get(String name) {
            TableState table = tables.get(name);

            if (table == null) {
                throw new StatisticsException("Unknown table: " + name);
            }

            return table;
        }
    }

    private static void demonstrate() {
        List<Double> values = new ArrayList<>();

        for (int i = 0; i < 500; i++) values.add(1.0);
        for (int i = 0; i < 200; i++) values.add(2.0);
        for (int i = 0; i < 100; i++) values.add(3.0);
        for (int i = 0; i < 200; i++) {
            values.add(4.0 + (i % 30));
        }

        values.add(null);
        values.add(null);

        ColumnStatistics stats = StatisticsCollector.collect(
                "customer_segment",
                values,
                8,
                3,
                HistogramStrategy.EQUI_DEPTH
        );

        Relation customers = new Relation(
                "customers",
                values.size(),
                Map.of("customer_segment", stats)
        );

        CardinalityService cardinality = new CardinalityService();

        System.out.println("COLUMN STATISTICS");
        System.out.println("Rows: " + stats.getRowCount());
        System.out.println("Distinct values: " + stats.getDistinctCount());
        System.out.println("Null fraction: " + stats.nullFraction());
        System.out.println("Minimum: " + stats.getMinimum());
        System.out.println("Maximum: " + stats.getMaximum());

        System.out.println("\nMOST COMMON VALUES");
        stats.getMostCommonValues().forEach(
                (value, frequency) ->
                        System.out.println(value + " -> " + frequency)
        );

        System.out.println("\nHISTOGRAM");
        stats.getHistogram().forEach(System.out::println);

        double estimated = cardinality.equality(stats, 1.0);

        long actual = values.stream()
                .filter(value -> value != null && value == 1.0)
                .count();

        System.out.println("\nEQUALITY ESTIMATION");
        System.out.println("Estimated rows: " + estimated);
        System.out.println("Actual rows: " + actual);
        System.out.println(
                "Q-error: " + cardinality.qError(estimated, actual)
        );

        System.out.println("\nRANGE SELECTIVITY");
        System.out.println(cardinality.range(stats, 2.0, 5.0));

        QueryPlanningService planner = new QueryPlanningService(
                new CostConfiguration(1.0, 3.0, 4.0),
                cardinality
        );

        QueryPlan plan = planner.planEquality(
                customers,
                "customer_segment",
                1.0,
                true
        );

        System.out.println("\nQUERY PLAN");
        System.out.println(plan);

        ColumnStatistics orderStats = StatisticsCollector.collect(
                "customer_segment",
                values.subList(0, 500),
                6,
                2,
                HistogramStrategy.EQUI_DEPTH
        );

        Relation orders = new Relation(
                "orders",
                500,
                Map.of("customer_segment", orderStats)
        );

        System.out.println("\nJOIN ESTIMATION");
        System.out.println(
                cardinality.join(
                        customers,
                        orders,
                        "customer_segment",
                        "customer_segment"
                )
        );

        StatisticsRegistry registry = new StatisticsRegistry(100);
        registry.register("customers", 1000);
        registry.modify("customers", 150);

        System.out.println("\nSTATISTICS LIFECYCLE");
        System.out.println("Needs ANALYZE: " +
                registry.needsAnalyze("customers"));
        System.out.println("State: " + registry.state("customers"));

        registry.analyzeAsync("customers").join();

        System.out.println("After ANALYZE: " +
                registry.state("customers"));

        // Empty and all-null columns must not cause division by zero.
        ColumnStatistics empty = StatisticsCollector.collect(
                "empty",
                List.of(),
                5,
                2,
                HistogramStrategy.EQUI_DEPTH
        );

        if (cardinality.equality(empty, 10) != 0) {
            throw new StatisticsException("Empty-column test failed.");
        }

        List<Double> nulls = new ArrayList<>();
        nulls.add(null);
        nulls.add(null);

        ColumnStatistics allNull = StatisticsCollector.collect(
                "nullable",
                nulls,
                5,
                2,
                HistogramStrategy.EQUI_DEPTH
        );

        if (allNull.nullFraction() != 1.0) {
            throw new StatisticsException("Null test failed.");
        }

        if (cardinality.qError(100, 100) != 1.0) {
            throw new StatisticsException("Q-error test failed.");
        }

        System.out.println("\nAll validation checks passed.");
        System.out.println("ANALYZE operations: " +
                registry.analyzeOperations());
    }

    public static void main(String[] args) {
        try {
            demonstrate();
        } catch (RuntimeException exception) {
            System.err.println(
                    "Statistics processing failed: " + exception.getMessage()
            );
            System.exitCode = 1;
        }
    }
}
