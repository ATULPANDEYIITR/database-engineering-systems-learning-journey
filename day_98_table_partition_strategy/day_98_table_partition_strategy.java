import java.time.LocalDate;
import java.time.YearMonth;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Collectors;

/*
 * Table Partition Strategy
 *
 * Enterprise-oriented partition management system.
 *
 * Features:
 * - Monthly range partitioning
 * - Partition lifecycle management
 * - Event routing
 * - Partition pruning
 * - Query planning
 * - Retention policies
 * - Index metadata
 * - Maintenance auditing
 * - Immutable domain records
 * - Transaction-like batch validation
 */

public class PartitionGovernance {

    enum PartitionState {
        ACTIVE,
        EMPTY,
        RETIRED
    }

    enum MaintenanceType {
        CREATE,
        INDEX,
        RETENTION,
        ANALYZE
    }

    static class PartitionException extends RuntimeException {
        PartitionException(String message) {
            super(message);
        }
    }

    static class ValidationException extends PartitionException {
        ValidationException(String message) {
            super(message);
        }
    }

    record Event(
        long eventId,
        LocalDate eventDate,
        long customerId,
        double amount,
        String category
    ) {
        Event {
            if (eventId <= 0 || customerId <= 0) {
                throw new ValidationException(
                    "Identifiers must be positive."
                );
            }

            if (eventDate == null) {
                throw new ValidationException("Event date is required.");
            }

            if (!Double.isFinite(amount) || amount < 0) {
                throw new ValidationException("Invalid event amount.");
            }

            if (category == null || category.isBlank()) {
                throw new ValidationException("Category is required.");
            }
        }
    }

    record QueryPlan(
        List<String> scanned,
        List<String> pruned,
        double pruningRatio
    ) {
        QueryPlan {
            scanned = List.copyOf(scanned);
            pruned = List.copyOf(pruned);
        }
    }

    record QueryResult(
        QueryPlan plan,
        List<Event> events,
        long examinedRows
    ) {
        QueryResult {
            events = List.copyOf(events);
        }
    }

    record MaintenanceRecord(
        MaintenanceType type,
        LocalDate executionDate,
        String description,
        int affectedPartitions
    ) {}

    static final class RetentionPolicy {
        private final int months;

        RetentionPolicy(int months) {
            if (months < 1) {
                throw new ValidationException(
                    "Retention must be at least one month."
                );
            }

            this.months = months;
        }

        LocalDate cutoff(LocalDate currentDate) {
            return YearMonth.from(currentDate)
                .minusMonths(months - 1)
                .atDay(1);
        }
    }

    static final class Partition {
        private final String name;
        private final LocalDate start;
        private final LocalDate end;

        private final Map<Long, Event> events = new HashMap<>();
        private final Set<String> indexes = new TreeSet<>();

        private PartitionState state = PartitionState.EMPTY;

        Partition(LocalDate start) {
            YearMonth month = YearMonth.from(start);

            this.start = month.atDay(1);
            this.end = month.plusMonths(1).atDay(1);
            this.name = String.format(
                "events_%04d_%02d",
                month.getYear(),
                month.getMonthValue()
            );
        }

        boolean contains(LocalDate date) {
            return !date.isBefore(start) && date.isBefore(end);
        }

        void insert(Event event) {
            if (!contains(event.eventDate())) {
                throw new PartitionException(
                    "Event is outside partition " + name
                );
            }

            if (events.putIfAbsent(event.eventId(), event) != null) {
                throw new PartitionException("Duplicate event ID.");
            }

            state = PartitionState.ACTIVE;
        }

        int rowCount() {
            return events.size();
        }

        long estimatedBytes() {
            return events.size() * 128L;
        }

        String name() {
            return name;
        }

        LocalDate start() {
            return start;
        }

        LocalDate end() {
            return end;
        }

        PartitionState state() {
            return state;
        }

        Set<String> indexes() {
            return Collections.unmodifiableSet(indexes);
        }

        List<Event> events() {
            return List.copyOf(events.values());
        }
    }

    static final class PartitionCatalog {
        private final Map<String, Partition> partitions =
            new TreeMap<>();

        private final Set<Long> globalEventIds = new HashSet<>();

        private final List<MaintenanceRecord> auditLog =
            new ArrayList<>();

        private final RetentionPolicy retentionPolicy;

        PartitionCatalog(RetentionPolicy retentionPolicy) {
            this.retentionPolicy = retentionPolicy;
        }

        Partition create(LocalDate date) {
            YearMonth month = YearMonth.from(date);

            String name = String.format(
                "events_%04d_%02d",
                month.getYear(),
                month.getMonthValue()
            );

            Partition existing = partitions.get(name);

            if (existing != null) {
                return existing;
            }

            Partition partition = new Partition(
                month.atDay(1)
            );

            partitions.put(name, partition);

            auditLog.add(new MaintenanceRecord(
                MaintenanceType.CREATE,
                LocalDate.now(),
                "Created " + name,
                1
            ));

            return partition;
        }

        List<String> createRange(
            LocalDate start,
            LocalDate end
        ) {
            if (start == null || end == null ||
                !start.isBefore(end)) {
                throw new ValidationException(
                    "Invalid partition range."
                );
            }

            List<String> created = new ArrayList<>();

            YearMonth current = YearMonth.from(start);
            YearMonth last = YearMonth.from(end.minusDays(1));

            while (!current.isAfter(last)) {
                created.add(
                    create(current.atDay(1)).name()
                );

                current = current.plusMonths(1);
            }

            return List.copyOf(created);
        }

        Partition route(LocalDate date) {
            if (date == null) {
                throw new ValidationException("Date is required.");
            }

            String name = String.format(
                "events_%04d_%02d",
                date.getYear(),
                date.getMonthValue()
            );

            Partition partition = partitions.get(name);

            if (partition == null || !partition.contains(date)) {
                throw new PartitionException(
                    "No partition for " + date
                );
            }

            return partition;
        }

        synchronized void insert(Event event) {
            if (globalEventIds.contains(event.eventId())) {
                throw new PartitionException("Duplicate global event ID.");
            }

            Partition partition = route(event.eventDate());

            partition.insert(event);
            globalEventIds.add(event.eventId());
        }

        synchronized void insertBatch(List<Event> events) {
            Set<Long> batchIds = new HashSet<>();

            // Pre-validation prevents ordinary validation failures
            // from leaving a partially inserted batch.
            for (Event event : events) {
                if (event == null) {
                    throw new ValidationException("Null event.");
                }

                if (globalEventIds.contains(event.eventId()) ||
                    !batchIds.add(event.eventId())) {
                    throw new PartitionException(
                        "Duplicate event in batch."
                    );
                }

                route(event.eventDate());
            }

            // Events are routed only after every record is validated.
            for (Event event : events) {
                insert(event);
            }
        }

        void createIndex(String indexName) {
            if (indexName == null ||
                !indexName.matches("[a-z][a-z0-9_]{0,62}")) {
                throw new ValidationException("Invalid index name.");
            }

            for (Partition partition : partitions.values()) {
                partition.indexes.add(indexName);
            }

            auditLog.add(new MaintenanceRecord(
                MaintenanceType.INDEX,
                LocalDate.now(),
                "Index " + indexName + " registered",
                partitions.size()
            ));
        }

        QueryPlan plan(LocalDate start, LocalDate end) {
            if (start == null || end == null ||
                !start.isBefore(end)) {
                throw new ValidationException(
                    "Invalid query interval."
                );
            }

            List<String> scanned = new ArrayList<>();
            List<String> pruned = new ArrayList<>();

            for (Partition partition : partitions.values()) {
                boolean overlaps =
                    partition.start().isBefore(end) &&
                    start.isBefore(partition.end());

                if (overlaps) {
                    scanned.add(partition.name());
                } else {
                    pruned.add(partition.name());
                }
            }

            double ratio = partitions.isEmpty()
                ? 0.0
                : (double) pruned.size() / partitions.size();

            return new QueryPlan(scanned, pruned, ratio);
        }

        QueryResult query(
            LocalDate start,
            LocalDate end,
            String category,
            double minimumAmount
        ) {
            if (!Double.isFinite(minimumAmount) ||
                minimumAmount < 0) {
                throw new ValidationException(
                    "Invalid minimum amount."
                );
            }

            QueryPlan plan = plan(start, end);

            List<Event> results = new ArrayList<>();
            AtomicLong examined = new AtomicLong();

            for (String name : plan.scanned()) {
                Partition partition = partitions.get(name);

                partition.events().stream()
                    .filter(event -> {
                        examined.incrementAndGet();
                        return !event.eventDate().isBefore(start)
                            && event.eventDate().isBefore(end);
                    })
                    .filter(event ->
                        category == null ||
                        category.isBlank() ||
                        event.category().equals(category)
                    )
                    .filter(event ->
                        event.amount() >= minimumAmount
                    )
                    .forEach(results::add);
            }

            results.sort(
                Comparator.comparing(Event::eventDate)
                    .thenComparingLong(Event::eventId)
            );

            return new QueryResult(
                plan,
                results,
                examined.get()
            );
        }

        synchronized List<String> maintain(LocalDate currentDate) {
            LocalDate cutoff =
                retentionPolicy.cutoff(currentDate);

            List<String> removed = new ArrayList<>();

            List<String> candidates = partitions.values()
                .stream()
                .filter(partition ->
                    !partition.end().isAfter(cutoff)
                )
                .map(Partition::name)
                .collect(Collectors.toList());

            for (String name : candidates) {
                Partition partition = partitions.remove(name);

                for (Event event : partition.events()) {
                    globalEventIds.remove(event.eventId());
                }

                removed.add(name);
            }

            auditLog.add(new MaintenanceRecord(
                MaintenanceType.RETENTION,
                currentDate,
                "Removed expired partitions",
                removed.size()
            ));

            return List.copyOf(removed);
        }

        void report() {
            System.out.println("\nPARTITION INVENTORY");

            int totalRows = 0;
            long totalBytes = 0;

            for (Partition partition : partitions.values()) {
                totalRows += partition.rowCount();
                totalBytes += partition.estimatedBytes();

                System.out.printf(
                    "%s | [%s, %s) | rows=%d | bytes=%d | state=%s%n",
                    partition.name(),
                    partition.start(),
                    partition.end(),
                    partition.rowCount(),
                    partition.estimatedBytes(),
                    partition.state()
                );
            }

            System.out.println("Partitions: " + partitions.size());
            System.out.println("Rows: " + totalRows);
            System.out.println("Estimated bytes: " + totalBytes);
        }

        List<MaintenanceRecord> auditLog() {
            return List.copyOf(auditLog);
        }

        int partitionCount() {
            return partitions.size();
        }

        int totalRows() {
            return globalEventIds.size();
        }
    }

    static List<Event> sampleEvents() {
        return List.of(
            new Event(1001, LocalDate.parse("2026-01-05"),
                101, 1200, "SALES"),
            new Event(1002, LocalDate.parse("2026-01-15"),
                102, 800, "SUPPORT"),
            new Event(1003, LocalDate.parse("2026-02-03"),
                103, 2100, "SALES"),
            new Event(1004, LocalDate.parse("2026-02-19"),
                104, 500, "FINANCE"),
            new Event(1005, LocalDate.parse("2026-03-08"),
                105, 1500, "SALES"),
            new Event(1006, LocalDate.parse("2026-03-21"),
                106, 900, "SUPPORT"),
            new Event(1007, LocalDate.parse("2026-04-11"),
                107, 3000, "FINANCE"),
            new Event(1008, LocalDate.parse("2026-04-25"),
                108, 700, "SALES"),
            new Event(1009, LocalDate.parse("2026-05-02"),
                109, 1100, "SALES"),
            new Event(1010, LocalDate.parse("2026-05-17"),
                110, 400, "SUPPORT"),
            new Event(1011, LocalDate.parse("2026-06-06"),
                111, 1800, "FINANCE"),
            new Event(1012, LocalDate.parse("2026-06-22"),
                112, 950, "SALES")
        );
    }

    static void runTests(PartitionCatalog catalog) {
        if (catalog.partitionCount() != 6) {
            throw new AssertionError("Incorrect partition count.");
        }

        if (catalog.totalRows() != 12) {
            throw new AssertionError("Incorrect row count.");
        }

        QueryPlan plan = catalog.plan(
            LocalDate.parse("2026-02-01"),
            LocalDate.parse("2026-04-01")
        );

        if (plan.scanned().size() != 2 ||
            plan.pruned().size() != 4) {
            throw new AssertionError("Pruning test failed.");
        }

        QueryResult result = catalog.query(
            LocalDate.parse("2026-01-01"),
            LocalDate.parse("2026-03-01"),
            "SALES",
            0
        );

        if (result.events().size() != 2) {
            throw new AssertionError("Filtering test failed.");
        }

        try {
            catalog.insert(sampleEvents().get(0));
            throw new AssertionError("Duplicate was accepted.");
        } catch (PartitionException expected) {
            // Expected.
        }

        try {
            catalog.insert(new Event(
                5000,
                LocalDate.parse("2026-07-01"),
                500,
                100,
                "SALES"
            ));

            throw new AssertionError("Missing partition was accepted.");
        } catch (PartitionException expected) {
            // Expected.
        }

        System.out.println("All tests passed.");
    }

    public static void main(String[] args) {
        try {
            RetentionPolicy policy = new RetentionPolicy(4);

            PartitionCatalog catalog =
                new PartitionCatalog(policy);

            catalog.createRange(
                LocalDate.parse("2026-01-01"),
                LocalDate.parse("2026-07-01")
            );

            catalog.createIndex("idx_customer_id");
            catalog.createIndex("idx_category");

            catalog.insertBatch(sampleEvents());

            System.out.println("\nQUERY EXECUTION");

            QueryResult result = catalog.query(
                LocalDate.parse("2026-02-01"),
                LocalDate.parse("2026-05-01"),
                null,
                0
            );

            System.out.println(
                "Scanned partitions: " +
                result.plan().scanned()
            );

            System.out.println(
                "Pruned partitions: " +
                result.plan().pruned()
            );

            System.out.printf(
                "Pruning ratio: %.2f%%%n",
                result.plan().pruningRatio() * 100
            );

            System.out.println(
                "Examined rows: " + result.examinedRows()
            );

            System.out.println(
                "Returned rows: " + result.events().size()
            );

            result.events().forEach(System.out::println);

            runTests(catalog);

            catalog.report();

            System.out.println("\nRETENTION MAINTENANCE");

            List<String> removed = catalog.maintain(
                LocalDate.parse("2026-07-15")
            );

            System.out.println("Removed: " + removed);

            catalog.report();

            System.out.println("\nMAINTENANCE AUDIT");

            catalog.auditLog().forEach(System.out::println);

        } catch (Exception error) {
            System.err.println(
                "Application failure: " + error.getMessage()
            );

            System.exit(1);
        }
    }
}
