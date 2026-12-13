import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;

/**
 * Performance Engineering Project
 * Tune a deliberately slow database workload.
 *
 * Java 17 standalone workload simulator.
 *
 * Compile:
 *   javac PerformanceEngineering.java
 *
 * Run:
 *   java PerformanceEngineering
 *
 * Demonstrates:
 * - N+1 query pattern.
 * - Inefficient repeated scans.
 * - Single-pass aggregation.
 * - Benchmark measurements.
 * - Result consistency verification.
 *
 * Actual PostgreSQL index and query-plan optimization is
 * demonstrated in the SQL implementation.
 */
public class PerformanceEngineering {

    private static final int CUSTOMER_COUNT = 2000;
    private static final int ORDERS_PER_CUSTOMER = 10;
    private static final int BENCHMARK_RUNS = 5;

    private record Customer(int id, String name) {}

    private record Order(
        int id,
        int customerId,
        double amount,
        String status
    ) {}

    private record Summary(
        int customerId,
        String name,
        int totalOrders,
        double totalAmount
    ) {}

    private record Benchmark(
        String name,
        double average,
        double median,
        double minimum,
        double maximum
    ) {}

    private static final List<Customer> customers =
        new ArrayList<>();

    private static final List<Order> orders =
        new ArrayList<>();

    private static void generateData() {
        int orderId = 1;

        for (int i = 1; i <= CUSTOMER_COUNT; i++) {
            customers.add(
                new Customer(i, "Customer " + i)
            );

            for (int j = 1; j <= ORDERS_PER_CUSTOMER; j++) {
                String status;

                if (j % 3 == 0) {
                    status = "completed";
                } else if (j % 3 == 1) {
                    status = "pending";
                } else {
                    status = "cancelled";
                }

                double amount = 50.0 + j * 13.75;

                orders.add(
                    new Order(
                        orderId++,
                        i,
                        amount,
                        status
                    )
                );
            }
        }
    }

    private static List<Summary> slowWorkload() {
        List<Summary> results = new ArrayList<>(
            customers.size()
        );

        // Repeated full scans simulate inefficient database queries.
        for (Customer customer : customers) {
            int count = 0;
            double total = 0.0;

            for (Order order : orders) {
                if (
                    order.customerId() == customer.id() &&
                    order.status().equals("completed")
                ) {
                    count++;
                    total += order.amount();
                }
            }

            results.add(
                new Summary(
                    customer.id(),
                    customer.name(),
                    count,
                    total
                )
            );
        }

        return results;
    }

    private static List<Summary> optimizedWorkload() {
        int[] counts = new int[CUSTOMER_COUNT + 1];
        double[] totals = new double[CUSTOMER_COUNT + 1];

        // One-pass aggregation, analogous to a database GROUP BY.
        for (Order order : orders) {
            if (
                order.status().equals("completed") &&
                order.customerId() >= 1 &&
                order.customerId() <= CUSTOMER_COUNT
            ) {
                counts[order.customerId()]++;
                totals[order.customerId()] += order.amount();
            }
        }

        List<Summary> results = new ArrayList<>(
            customers.size()
        );

        for (Customer customer : customers) {
            int id = customer.id();

            results.add(
                new Summary(
                    id,
                    customer.name(),
                    counts[id],
                    totals[id]
                )
            );
        }

        return results;
    }

    private static Benchmark benchmark(
        String name,
        java.util.function.Supplier<List<Summary>> workload
    ) {
        List<Double> durations = new ArrayList<>();

        for (int i = 0; i < BENCHMARK_RUNS; i++) {
            long start = System.nanoTime();

            List<Summary> result = workload();

            long end = System.nanoTime();

            if (result.size() != customers.size()) {
                throw new IllegalStateException(
                    "Invalid result size."
                );
            }

            durations.add(
                (end - start) / 1_000_000.0
            );
        }

        durations.sort(Comparator.naturalOrder());

        double average = durations.stream()
            .mapToDouble(Double::doubleValue)
            .average()
            .orElseThrow();

        double median = durations.get(
            durations.size() / 2
        );

        return new Benchmark(
            name,
            average,
            median,
            durations.get(0),
            durations.get(durations.size() - 1)
        );
    }

    private static void printBenchmark(Benchmark result) {
        System.out.println("\n" + result.name());

        System.out.printf(
            "Average: %.3f ms%n",
            result.average()
        );

        System.out.printf(
            "Median:  %.3f ms%n",
            result.median()
        );

        System.out.printf(
            "Minimum: %.3f ms%n",
            result.minimum()
        );

        System.out.printf(
            "Maximum: %.3f ms%n",
            result.maximum()
        );
    }

    private static boolean verifyResults(
        List<Summary> baseline,
        List<Summary> optimized
    ) {
        if (baseline.size() != optimized.size()) {
            return false;
        }

        for (int i = 0; i < baseline.size(); i++) {
            Summary first = baseline.get(i);
            Summary second = optimized.get(i);

            if (
                first.customerId() != second.customerId() ||
                !Objects.equals(first.name(), second.name()) ||
                first.totalOrders() != second.totalOrders() ||
                Math.abs(
                    first.totalAmount() -
                    second.totalAmount()
                ) > 0.000001
            ) {
                return false;
            }
        }

        return true;
    }

    public static void main(String[] args) {
        try {
            System.out.println(
                "Performance Engineering Benchmark"
            );

            System.out.println("=".repeat(45));

            generateData();

            System.out.println(
                "Customers: " + customers.size()
            );

            System.out.println(
                "Orders: " + orders.size()
            );

            Benchmark baseline = benchmark(
                "Baseline N+1 workload",
                PerformanceEngineering::slowWorkload
            );

            Benchmark optimized = benchmark(
                "Optimized indexed aggregation",
                PerformanceEngineering::optimizedWorkload
            );

            List<Summary> baselineData = slowWorkload();
            List<Summary> optimizedData = optimizedWorkload();

            if (!verifyResults(baselineData, optimizedData)) {
                throw new IllegalStateException(
                    "Data consistency verification failed."
                );
            }

            printBenchmark(baseline);
            printBenchmark(optimized);

            double speedup = optimized.average() > 0
                ? baseline.average() / optimized.average()
                : 0.0;

            double reduction = baseline.average() > 0
                ? (
                    1.0 -
                    optimized.average() / baseline.average()
                  ) * 100.0
                : 0.0;

            System.out.println("\nPerformance comparison");
            System.out.println("=".repeat(45));

            System.out.printf(
                "Speedup: %.2fx%n",
                speedup
            );

            System.out.printf(
                "Execution-time reduction: %.2f%%%n",
                reduction
            );

            System.out.println(
                "Verified records: " + optimizedData.size()
            );

            System.out.println(
                "\nBenchmark completed successfully."
            );

        } catch (RuntimeException exception) {
            System.err.println(
                "Benchmark error: " + exception.getMessage()
            );

            System.exit(1);
        }
    }
}
