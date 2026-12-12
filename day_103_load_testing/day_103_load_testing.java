import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

public class LoadTesting {

    private static final int MAX_CONCURRENCY = 1000;
    private static final int MAX_SERVICE_MS = 60000;
    private static final double MAX_DURATION = 3600.0;

    static class Config {
        double duration = 5.0;
        int concurrency = 10;
        int serviceMs = 10;
    }

    static class Results {
        double elapsed;
        long completed;
        double throughput;
        double average;
        double minimum;
        double maximum;
        double p50;
        double p95;
        double p99;
        int maxConcurrency;
    }

    private static Config parseArguments(String[] args) {
        Config config = new Config();

        for (int i = 0; i < args.length; i++) {
            if (i + 1 >= args.length) {
                throw new IllegalArgumentException(
                    "Missing value for " + args[i]
                );
            }

            String option = args[i];
            String value = args[++i];

            try {
                switch (option) {
                    case "--duration":
                        config.duration = Double.parseDouble(value);
                        break;
                    case "--concurrency":
                        config.concurrency = Integer.parseInt(value);
                        break;
                    case "--service-ms":
                        config.serviceMs = Integer.parseInt(value);
                        break;
                    default:
                        throw new IllegalArgumentException(
                            "Unknown option: " + option
                        );
                }
            } catch (NumberFormatException exception) {
                throw new IllegalArgumentException(
                    "Invalid value for " + option
                );
            }
        }

        validate(config);
        return config;
    }

    private static void validate(Config config) {
        if (!Double.isFinite(config.duration) ||
            config.duration <= 0 || config.duration > MAX_DURATION) {
            throw new IllegalArgumentException(
                "Duration must be between 0 and 3600 seconds."
            );
        }

        if (config.concurrency < 1 ||
            config.concurrency > MAX_CONCURRENCY) {
            throw new IllegalArgumentException(
                "Concurrency must be between 1 and 1000."
            );
        }

        if (config.serviceMs < 1 ||
            config.serviceMs > MAX_SERVICE_MS) {
            throw new IllegalArgumentException(
                "Service time must be between 1 and 60000 ms."
            );
        }
    }

    private static double percentile(List<Double> sorted, double p) {
        if (sorted.isEmpty()) {
            return 0.0;
        }

        double position = (sorted.size() - 1) * p / 100.0;
        int lower = (int) Math.floor(position);
        int upper = (int) Math.ceil(position);

        return sorted.get(lower) +
            (sorted.get(upper) - sorted.get(lower)) *
            (position - lower);
    }

    private static Results runLoadTest(Config config)
            throws InterruptedException, ExecutionException {

        long start = System.nanoTime();
        long durationNanos = (long) (config.duration * 1_000_000_000L);
        long deadline = start + durationNanos;

        AtomicInteger active = new AtomicInteger(0);
        AtomicInteger maxActive = new AtomicInteger(0);
        AtomicLong completed = new AtomicLong(0);

        List<Double> latencies =
            Collections.synchronizedList(new ArrayList<>());

        ExecutorService executor =
            Executors.newFixedThreadPool(config.concurrency);

        List<Future<Void>> futures = new ArrayList<>();

        try {
            for (int i = 0; i < config.concurrency; i++) {
                Callable<Void> worker = () -> {
                    while (System.nanoTime() < deadline) {
                        long requestStart = System.nanoTime();

                        int current = active.incrementAndGet();
                        maxActive.accumulateAndGet(current, Math::max);

                        try {
                            TimeUnit.MILLISECONDS.sleep(config.serviceMs);

                            double latency =
                                (System.nanoTime() - requestStart)
                                / 1_000_000.0;

                            latencies.add(latency);
                            completed.incrementAndGet();

                        } finally {
                            active.decrementAndGet();
                        }
                    }

                    return null;
                };

                futures.add(executor.submit(worker));
            }

            for (Future<Void> future : futures) {
                future.get();
            }

        } finally {
            executor.shutdownNow();

            if (!executor.awaitTermination(10, TimeUnit.SECONDS)) {
                throw new IllegalStateException(
                    "Worker threads did not terminate."
                );
            }
        }

        long end = System.nanoTime();
        double elapsed = (end - start) / 1_000_000_000.0;

        if (latencies.isEmpty()) {
            throw new IllegalStateException("No requests completed.");
        }

        List<Double> sorted = new ArrayList<>(latencies);
        Collections.sort(sorted);

        double total = 0.0;

        for (double latency : sorted) {
            total += latency;
        }

        Results result = new Results();
        result.elapsed = elapsed;
        result.completed = completed.get();
        result.throughput = result.completed / elapsed;
        result.average = total / sorted.size();
        result.minimum = sorted.get(0);
        result.maximum = sorted.get(sorted.size() - 1);
        result.p50 = percentile(sorted, 50);
        result.p95 = percentile(sorted, 95);
        result.p99 = percentile(sorted, 99);
        result.maxConcurrency = maxActive.get();

        return result;
    }

    private static void printReport(Results r) {
        System.out.println("\n========== LOAD TEST REPORT ==========");
        System.out.printf("Actual duration       : %.3f seconds%n", r.elapsed);
        System.out.printf("Completed requests    : %d%n", r.completed);
        System.out.printf("Throughput            : %.2f requests/sec%n", r.throughput);
        System.out.printf("Average latency       : %.3f ms%n", r.average);
        System.out.printf("Minimum latency       : %.3f ms%n", r.minimum);
        System.out.printf("Maximum latency       : %.3f ms%n", r.maximum);
        System.out.printf("P50 latency           : %.3f ms%n", r.p50);
        System.out.printf("P95 latency           : %.3f ms%n", r.p95);
        System.out.printf("P99 latency           : %.3f ms%n", r.p99);
        System.out.printf("Maximum concurrency   : %d%n", r.maxConcurrency);
        System.out.println("======================================");
    }

    public static void main(String[] args) {
        try {
            Config config = parseArguments(args);
            Results results = runLoadTest(config);
            printReport(results);

        } catch (IllegalArgumentException |
                 InterruptedException |
                 ExecutionException |
                 IllegalStateException exception) {

            if (exception instanceof InterruptedException) {
                Thread.currentThread().interrupt();
            }

            System.err.println(
                "Load test failed: " + exception.getMessage()
            );
            System.exit(1);
        }
    }
}
