import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collections;
import java.util.EnumMap;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Collectors;

/*
 * Enterprise Performance Testing and Benchmarking Platform.
 *
 * Java 17, standard library only.
 *
 * Compile:
 * javac PerformanceBenchmark.java
 *
 * Execute:
 * java PerformanceBenchmark
 * java PerformanceBenchmark --test
 * java PerformanceBenchmark 100000 8 read-heavy
 */

public class PerformanceBenchmark {

    enum Operation {
        READ, WRITE, UPDATE, DELETE
    }

    enum Distribution {
        UNIFORM, READ_HEAVY, WRITE_HEAVY, BURST
    }

    enum RunStatus {
        CREATED, WARMING_UP, RUNNING, COMPLETED, FAILED
    }

    record BenchmarkConfig(
        int operationCount,
        int concurrency,
        int initialRecords,
        long seed,
        Distribution distribution
    ) {
        BenchmarkConfig {
            if (operationCount < 1 || operationCount > 10_000_000) {
                throw new IllegalArgumentException(
                    "Invalid operation count."
                );
            }

            if (concurrency < 1 || concurrency > 256) {
                throw new IllegalArgumentException(
                    "Concurrency must be between 1 and 256."
                );
            }

            if (initialRecords < 1 || initialRecords > 1_000_000) {
                throw new IllegalArgumentException(
                    "Invalid initial record count."
                );
            }

            Objects.requireNonNull(distribution);
        }
    }

    record OperationSample(
        Operation operation,
        long latencyNanos,
        boolean successful
    ) {}

    record BenchmarkResult(
        String runId,
        Instant startedAt,
        long totalOperations,
        long successfulOperations,
        long failedOperations,
        double durationSeconds,
        double throughput,
        Map<String, Double> latencyMicros,
        Map<Operation, Long> operationCounts,
        int finalRecordCount
    ) {
        BenchmarkResult {
            latencyMicros = Map.copyOf(latencyMicros);
            operationCounts = Map.copyOf(operationCounts);
        }
    }

    static final class BenchmarkException extends RuntimeException {
        BenchmarkException(String message) {
            super(message);
        }

        BenchmarkException(String message, Throwable cause) {
            super(message, cause);
        }
    }

    interface BenchmarkStore<K, V> {
        boolean insert(K key, V value);
        V read(K key);
        boolean update(K key, V value);
        boolean delete(K key);
        int size();
    }

    static final class InMemoryStore
        implements BenchmarkStore<Long, Long> {

        private final Map<Long, Long> records;

        InMemoryStore(int capacity) {
            records = new HashMap<>(capacity);
        }

        @Override
        public synchronized boolean insert(Long key, Long value) {
            return records.putIfAbsent(key, value) == null;
        }

        @Override
        public synchronized Long read(Long key) {
            return records.get(key);
        }

        @Override
        public synchronized boolean update(Long key, Long value) {
            if (!records.containsKey(key)) return false;
            records.put(key, value);
            return true;
        }

        @Override
        public synchronized boolean delete(Long key) {
            return records.remove(key) != null;
        }

        @Override
        public synchronized int size() {
            return records.size();
        }
    }

    static final class WorkloadPolicy {
        private final Distribution distribution;

        WorkloadPolicy(Distribution distribution) {
            this.distribution = distribution;
        }

        Operation choose() {
            int value = ThreadLocalRandom.current().nextInt(100);

            return switch (distribution) {
                case READ_HEAVY -> {
                    if (value < 80) yield Operation.READ;
                    if (value < 90) yield Operation.UPDATE;
                    if (value < 95) yield Operation.WRITE;
                    yield Operation.DELETE;
                }

                case WRITE_HEAVY -> {
                    if (value < 20) yield Operation.READ;
                    if (value < 55) yield Operation.WRITE;
                    if (value < 80) yield Operation.UPDATE;
                    yield Operation.DELETE;
                }

                case BURST -> {
                    if (value < 60) yield Operation.WRITE;
                    if (value < 85) yield Operation.READ;
                    if (value < 95) yield Operation.UPDATE;
                    yield Operation.DELETE;
                }

                case UNIFORM ->
                    Operation.values()[value % Operation.values().length];
            };
        }
    }

    static final class BenchmarkService {

        private final BenchmarkConfig config;
        private final BenchmarkStore<Long, Long> store;
        private final WorkloadPolicy policy;
        private final AtomicLong generatedKeys = new AtomicLong();

        private volatile RunStatus status = RunStatus.CREATED;

        BenchmarkService(BenchmarkConfig config) {
            this.config = config;
            this.store = new InMemoryStore(
                config.initialRecords() + config.operationCount()
            );
            this.policy = new WorkloadPolicy(config.distribution());

            for (long i = 1; i <= config.initialRecords(); i++) {
                store.insert(i, i * 10);
            }

            generatedKeys.set(config.initialRecords());
        }

        private OperationSample execute(
            Operation operation,
            long index
        ) {
            long key;

            if (operation == Operation.WRITE) {
                key = generatedKeys.incrementAndGet();
            } else {
                key = ThreadLocalRandom.current().nextLong(
                    1,
                    config.initialRecords() +
                    config.operationCount() + 1L
                );
            }

            long start = System.nanoTime();
            boolean successful;

            switch (operation) {
                case READ:
                    successful = store.read(key) != null;
                    break;

                case WRITE:
                    successful = store.insert(key, index * 17 + 1);
                    break;

                case UPDATE:
                    successful = store.update(key, index * 17 + 1);
                    break;

                case DELETE:
                    successful = store.delete(key);
                    break;

                default:
                    throw new IllegalStateException(
                        "Unsupported operation."
                    );
            }

            return new OperationSample(
                operation,
                System.nanoTime() - start,
                successful
            );
        }

        private Callable<List<OperationSample>> createWorker(
            int workerId,
            int operations
        ) {
            return () -> {
                List<OperationSample> samples =
                    new ArrayList<>(operations);

                for (int i = 0; i < operations; i++) {
                    Operation operation = policy.choose();

                    samples.add(execute(
                        operation,
                        ((long) workerId << 32) + i
                    ));
                }

                return samples;
            };
        }

        BenchmarkResult executeBenchmark() {
            if (status != RunStatus.CREATED) {
                throw new BenchmarkException(
                    "A benchmark instance can execute only once."
                );
            }

            status = RunStatus.WARMING_UP;

            // Warm-up is excluded from reported measurements.
            for (int i = 0; i < 5000; i++) {
                store.read((long) (i % config.initialRecords()) + 1);
            }

            status = RunStatus.RUNNING;

            Instant startedAt = Instant.now();
            long start = System.nanoTime();

            ExecutorService executor =
                Executors.newFixedThreadPool(config.concurrency());

            List<Future<List<OperationSample>>> futures =
                new ArrayList<>();

            try {
                int base = config.operationCount() /
                    config.concurrency();

                int remainder = config.operationCount() %
                    config.concurrency();

                for (int worker = 0;
                     worker < config.concurrency();
                     worker++) {

                    int assigned = base + (worker < remainder ? 1 : 0);

                    futures.add(executor.submit(
                        createWorker(worker, assigned)
                    ));
                }

                List<OperationSample> allSamples =
                    new ArrayList<>(config.operationCount());

                for (Future<List<OperationSample>> future : futures) {
                    allSamples.addAll(future.get());
                }

                long end = System.nanoTime();
                double duration = (end - start) / 1_000_000_000.0;

                BenchmarkResult result =
                    calculateResult(allSamples, startedAt, duration);

                status = RunStatus.COMPLETED;
                return result;

            } catch (InterruptedException exception) {
                Thread.currentThread().interrupt();
                status = RunStatus.FAILED;
                throw new BenchmarkException(
                    "Benchmark interrupted.", exception
                );

            } catch (ExecutionException exception) {
                status = RunStatus.FAILED;

                throw new BenchmarkException(
                    "Worker execution failed.",
                    exception.getCause()
                );

            } finally {
                executor.shutdownNow();

                try {
                    if (!executor.awaitTermination(5, TimeUnit.SECONDS)) {
                        status = RunStatus.FAILED;
                    }
                } catch (InterruptedException exception) {
                    Thread.currentThread().interrupt();
                    status = RunStatus.FAILED;
                }
            }
        }

        private BenchmarkResult calculateResult(
            List<OperationSample> samples,
            Instant startedAt,
            double duration
        ) {
            List<Long> sorted = samples.stream()
                .map(OperationSample::latencyNanos)
                .sorted()
                .toList();

            long successful = samples.stream()
                .filter(OperationSample::successful)
                .count();

            Map<Operation, Long> counts =
                new EnumMap<>(Operation.class);

            for (Operation operation : Operation.values()) {
                counts.put(
                    operation,
                    samples.stream()
                        .filter(sample ->
                            sample.operation() == operation)
                        .count()
                );
            }

            Map<String, Double> latency = new HashMap<>();

            latency.put("min", toMicros(sorted.get(0)));
            latency.put("mean", toMicros(
                sorted.stream().mapToLong(Long::longValue)
                    .average().orElse(0)
            ));
            latency.put("p50", toMicros(percentile(sorted, 0.50)));
            latency.put("p90", toMicros(percentile(sorted, 0.90)));
            latency.put("p95", toMicros(percentile(sorted, 0.95)));
            latency.put("p99", toMicros(percentile(sorted, 0.99)));
            latency.put("max", toMicros(
                sorted.get(sorted.size() - 1)
            ));

            return new BenchmarkResult(
                UUID.randomUUID().toString(),
                startedAt,
                samples.size(),
                successful,
                samples.size() - successful,
                duration,
                samples.size() / duration,
                latency,
                counts,
                store.size()
            );
        }

        private static long percentile(
            List<Long> sorted,
            double fraction
        ) {
            int index = Math.max(
                0,
                (int) Math.ceil(fraction * sorted.size()) - 1
            );

            return sorted.get(index);
        }

        private static double toMicros(long nanos) {
            return nanos / 1000.0;
        }

        RunStatus getStatus() {
            return status;
        }
    }

    static final class ReportService {

        static void print(BenchmarkResult result) {
            System.out.println("\n========== ENTERPRISE BENCHMARK ==========");
            System.out.println("Run ID: " + result.runId());
            System.out.println("Started: " + result.startedAt());
            System.out.println("Operations: " + result.totalOperations());
            System.out.println("Successful: " + result.successfulOperations());
            System.out.println("Failed: " + result.failedOperations());

            System.out.printf(
                "Duration: %.3f seconds%n",
                result.durationSeconds()
            );

            System.out.printf(
                "Throughput: %.2f operations/sec%n",
                result.throughput()
            );

            System.out.println("\nLatency (microseconds):");

            result.latencyMicros().entrySet().stream()
                .sorted(Map.Entry.comparingByKey())
                .forEach(entry ->
                    System.out.printf(
                        "%-10s %.3f%n",
                        entry.getKey(),
                        entry.getValue()
                    )
                );

            System.out.println("\nOperation counts:");

            result.operationCounts().forEach(
                (operation, count) ->
                    System.out.println(operation + ": " + count)
            );

            System.out.println(
                "Final records: " + result.finalRecordCount()
            );

            System.out.println("==========================================");
        }

        static void exportJson(
            BenchmarkResult result,
            Path destination
        ) throws IOException {
            StringBuilder json = new StringBuilder();

            json.append("{\n");
            json.append("  \"runId\": \"")
                .append(result.runId()).append("\",\n");
            json.append("  \"startedAt\": \"")
                .append(result.startedAt()).append("\",\n");
            json.append("  \"totalOperations\": ")
                .append(result.totalOperations()).append(",\n");
            json.append("  \"successfulOperations\": ")
                .append(result.successfulOperations()).append(",\n");
            json.append("  \"failedOperations\": ")
                .append(result.failedOperations()).append(",\n");
            json.append("  \"durationSeconds\": ")
                .append(result.durationSeconds()).append(",\n");
            json.append("  \"throughput\": ")
                .append(result.throughput()).append(",\n");
            json.append("  \"finalRecordCount\": ")
                .append(result.finalRecordCount()).append(",\n");

            json.append("  \"latencyMicros\": {");

            List<String> latencyEntries =
                result.latencyMicros().entrySet().stream()
                    .map(entry ->
                        "\"" + entry.getKey() + "\": " +
                        entry.getValue())
                    .toList();

            json.append(String.join(", ", latencyEntries));
            json.append("}\n}");

            Path absolute = destination.toAbsolutePath();
            Path parent = absolute.getParent();

            Files.createDirectories(parent);

            Files.writeString(
                absolute,
                json.toString(),
                StandardOpenOption.CREATE,
                StandardOpenOption.TRUNCATE_EXISTING,
                StandardOpenOption.WRITE
            );
        }
    }

    static void runTests() {
        BenchmarkConfig config = new BenchmarkConfig(
            10000, 4, 1000, 42,
            Distribution.READ_HEAVY
        );

        BenchmarkService service = new BenchmarkService(config);

        BenchmarkResult result = service.executeBenchmark();

        if (result.totalOperations() != 10000) {
            throw new AssertionError("Operation count mismatch.");
        }

        if (result.successfulOperations() +
            result.failedOperations() != result.totalOperations()) {
            throw new AssertionError("Accounting mismatch.");
        }

        if (result.throughput() <= 0) {
            throw new AssertionError("Invalid throughput.");
        }

        if (result.latencyMicros().get("p99") < 0) {
            throw new AssertionError("Invalid P99.");
        }

        if (service.getStatus() != RunStatus.COMPLETED) {
            throw new AssertionError("Invalid final state.");
        }

        System.out.println("All Java tests passed.");
    }

    public static void main(String[] args) {
        try {
            if (args.length > 0 && args[0].equals("--test")) {
                runTests();
                return;
            }

            int operations = args.length > 0
                ? Integer.parseInt(args[0]) : 100000;

            int concurrency = args.length > 1
                ? Integer.parseInt(args[1]) : 8;

            Distribution distribution = args.length > 2
                ? Distribution.valueOf(args[2].toUpperCase())
                : Distribution.READ_HEAVY;

            BenchmarkConfig config = new BenchmarkConfig(
                operations,
                concurrency,
                20000,
                42,
                distribution
            );

            BenchmarkService service = new BenchmarkService(config);

            BenchmarkResult result = service.executeBenchmark();

            ReportService.print(result);

            ReportService.exportJson(
                result,
                Path.of("benchmark-java.json")
            );

            System.out.println("JSON report exported.");

        } catch (Exception exception) {
            System.err.println(
                "Benchmark failed: " + exception.getMessage()
            );
            System.exit(1);
        }
    }
}
