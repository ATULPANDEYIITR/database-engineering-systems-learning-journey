import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.EnumMap;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.function.Predicate;
import java.util.stream.Collectors;

/*
 * Enterprise Partition Governance System
 *
 * Java 17 implementation of:
 * - Range partitioning
 * - List partitioning
 * - Hash partitioning
 * - Partition lifecycle management
 * - Routing and query pruning
 * - Record migration
 * - Validation and policy enforcement
 * - Operational reporting
 */

public class PartitionGovernance {

    enum Strategy {
        RANGE, LIST, HASH
    }

    enum PartitionStatus {
        ACTIVE, DEFAULT, RETIRED
    }

    record DataRecord(
        long id,
        long partitionKey,
        String payload,
        Instant createdAt
    ) {
        DataRecord {
            if (id <= 0) {
                throw new IllegalArgumentException("ID must be positive");
            }

            Objects.requireNonNull(payload);
            Objects.requireNonNull(createdAt);
        }
    }

    record PartitionStatistics(
        String partitionName,
        Strategy strategy,
        PartitionStatus status,
        int recordCount
    ) {}

    record QueryPlan(
        List<String> selectedPartitions,
        int totalPartitions,
        boolean pruningApplied
    ) {
        QueryPlan {
            selectedPartitions = List.copyOf(selectedPartitions);
        }
    }

    static class PartitionException extends RuntimeException {
        PartitionException(String message) {
            super(message);
        }
    }

    interface PartitionPolicy {
        boolean matches(long key);
        void validate();
    }

    static final class RangePolicy implements PartitionPolicy {
        private final long lower;
        private final long upper;

        RangePolicy(long lower, long upper) {
            this.lower = lower;
            this.upper = upper;
            validate();
        }

        @Override
        public boolean matches(long key) {
            return key >= lower && key < upper;
        }

        @Override
        public void validate() {
            if (lower >= upper) {
                throw new PartitionException("Invalid range bounds");
            }
        }

        long lower() {
            return lower;
        }

        long upper() {
            return upper;
        }
    }

    static final class ListPolicy implements PartitionPolicy {
        private final Set<Long> values;

        ListPolicy(Collection<Long> values) {
            this.values = Set.copyOf(values);
            validate();
        }

        @Override
        public boolean matches(long key) {
            return values.contains(key);
        }

        @Override
        public void validate() {
            if (values.isEmpty()) {
                throw new PartitionException("List cannot be empty");
            }
        }

        Set<Long> values() {
            return values;
        }
    }

    static final class HashPolicy implements PartitionPolicy {
        private final int modulus;
        private final int remainder;

        HashPolicy(int modulus, int remainder) {
            this.modulus = modulus;
            this.remainder = remainder;
            validate();
        }

        @Override
        public boolean matches(long key) {
            return Math.floorMod(key, modulus) == remainder;
        }

        @Override
        public void validate() {
            if (
                modulus <= 0 ||
                remainder < 0 ||
                remainder >= modulus
            ) {
                throw new PartitionException("Invalid hash policy");
            }
        }

        int modulus() {
            return modulus;
        }

        int remainder() {
            return remainder;
        }
    }

    static final class Partition {
        private final String name;
        private final Strategy strategy;
        private final PartitionPolicy policy;
        private final PartitionStatus status;
        private final Map<Long, DataRecord> records = new HashMap<>();

        Partition(
            String name,
            Strategy strategy,
            PartitionPolicy policy,
            PartitionStatus status
        ) {
            if (name == null || name.isBlank()) {
                throw new PartitionException("Invalid partition name");
            }

            this.name = name;
            this.strategy = Objects.requireNonNull(strategy);
            this.policy = policy;
            this.status = Objects.requireNonNull(status);

            if (status == PartitionStatus.ACTIVE) {
                Objects.requireNonNull(policy).validate();
            }
        }

        boolean matches(long key) {
            return status == PartitionStatus.ACTIVE &&
                policy.matches(key);
        }

        String name() {
            return name;
        }

        Strategy strategy() {
            return strategy;
        }

        PartitionStatus status() {
            return status;
        }

        Map<Long, DataRecord> records() {
            return records;
        }
    }

    static final class PartitionRepository {
        private final Strategy strategy;
        private final Map<String, Partition> partitions = new HashMap<>();
        private final Map<Long, String> recordIndex = new HashMap<>();
        private String defaultPartition;

        PartitionRepository(Strategy strategy) {
            this.strategy = Objects.requireNonNull(strategy);
        }

        void register(Partition partition) {
            if (partition.strategy() != strategy) {
                throw new PartitionException("Strategy mismatch");
            }

            if (partitions.containsKey(partition.name())) {
                throw new PartitionException("Duplicate partition");
            }

            if (partition.status() == PartitionStatus.DEFAULT) {
                if (defaultPartition != null) {
                    throw new PartitionException("Multiple default partitions");
                }

                defaultPartition = partition.name();
                partitions.put(partition.name(), partition);
                return;
            }

            validateAgainstExisting(partition);
            partitions.put(partition.name(), partition);
        }

        private void validateAgainstExisting(Partition candidate) {
            for (Partition existing : partitions.values()) {
                if (existing.status() != PartitionStatus.ACTIVE) {
                    continue;
                }

                if (strategy == Strategy.RANGE) {
                    RangePolicy a = (RangePolicy) candidate.policy;
                    RangePolicy b = (RangePolicy) existing.policy;

                    if (a.lower() < b.upper() && b.lower() < a.upper()) {
                        throw new PartitionException("Overlapping ranges");
                    }
                }

                if (strategy == Strategy.LIST) {
                    ListPolicy a = (ListPolicy) candidate.policy;
                    ListPolicy b = (ListPolicy) existing.policy;

                    if (!java.util.Collections.disjoint(
                        a.values(),
                        b.values()
                    )) {
                        throw new PartitionException("Duplicate list values");
                    }
                }

                if (strategy == Strategy.HASH) {
                    HashPolicy a = (HashPolicy) candidate.policy;
                    HashPolicy b = (HashPolicy) existing.policy;

                    if (
                        a.modulus() != b.modulus() ||
                        a.remainder() == b.remainder()
                    ) {
                        throw new PartitionException("Conflicting hash policy");
                    }
                }
            }
        }

        Partition resolve(long key) {
            return partitions.values()
                .stream()
                .filter(p -> p.matches(key))
                .findFirst()
                .orElseGet(() -> {
                    if (defaultPartition == null) {
                        throw new PartitionException(
                            "No partition for key " + key
                        );
                    }

                    return partitions.get(defaultPartition);
                });
        }

        void insert(DataRecord record) {
            Objects.requireNonNull(record);

            if (recordIndex.containsKey(record.id())) {
                throw new PartitionException("Duplicate record ID");
            }

            Partition target = resolve(record.partitionKey());

            target.records().put(record.id(), record);
            recordIndex.put(record.id(), target.name());
        }

        void insertBatch(List<DataRecord> batch) {
            Set<Long> incoming = new HashSet<>();
            List<Map.Entry<Partition, DataRecord>> prepared =
                new ArrayList<>();

            // Prepare all writes before changing repository state.
            for (DataRecord record : batch) {
                if (
                    recordIndex.containsKey(record.id()) ||
                    !incoming.add(record.id())
                ) {
                    throw new PartitionException("Duplicate batch ID");
                }

                prepared.add(Map.entry(
                    resolve(record.partitionKey()),
                    record
                ));
            }

            for (var entry : prepared) {
                entry.getKey().records().put(
                    entry.getValue().id(),
                    entry.getValue()
                );

                recordIndex.put(
                    entry.getValue().id(),
                    entry.getKey().name()
                );
            }
        }

        Optional<DataRecord> find(long id) {
            String partitionName = recordIndex.get(id);

            if (partitionName == null) {
                return Optional.empty();
            }

            return Optional.ofNullable(
                partitions.get(partitionName).records().get(id)
            );
        }

        String move(long id, long newKey) {
            String oldName = recordIndex.get(id);

            if (oldName == null) {
                throw new PartitionException("Record not found");
            }

            Partition source = partitions.get(oldName);
            Partition destination = resolve(newKey);

            DataRecord original = source.records().get(id);

            DataRecord updated = new DataRecord(
                original.id(),
                newKey,
                original.payload(),
                original.createdAt()
            );

            if (!oldName.equals(destination.name())) {
                source.records().remove(id);
            }

            destination.records().put(id, updated);
            recordIndex.put(id, destination.name());

            return destination.name();
        }

        boolean delete(long id) {
            String name = recordIndex.remove(id);

            if (name == null) return false;

            partitions.get(name).records().remove(id);
            return true;
        }

        QueryPlan planRangeQuery(long lower, long upper) {
            if (strategy != Strategy.RANGE) {
                throw new PartitionException("Range plan unavailable");
            }

            if (lower >= upper) {
                throw new PartitionException("Invalid query interval");
            }

            List<String> selected = partitions.values()
                .stream()
                .filter(p ->
                    p.status() == PartitionStatus.DEFAULT ||
                    overlaps((RangePolicy) p.policy, lower, upper)
                )
                .map(Partition::name)
                .sorted()
                .toList();

            return new QueryPlan(
                selected,
                partitions.size(),
                selected.size() < partitions.size()
            );
        }

        private boolean overlaps(
            RangePolicy policy,
            long lower,
            long upper
        ) {
            return policy.lower() < upper && lower < policy.upper();
        }

        List<DataRecord> query(
            QueryPlan plan,
            Predicate<DataRecord> filter
        ) {
            return plan.selectedPartitions()
                .stream()
                .map(partitions::get)
                .filter(Objects::nonNull)
                .flatMap(p -> p.records().values().stream())
                .filter(filter)
                .sorted(Comparator.comparingLong(DataRecord::id))
                .toList();
        }

        List<PartitionStatistics> statistics() {
            return partitions.values()
                .stream()
                .map(p -> new PartitionStatistics(
                    p.name(),
                    p.strategy(),
                    p.status(),
                    p.records().size()
                ))
                .sorted(Comparator.comparing(
                    PartitionStatistics::partitionName
                ))
                .toList();
        }

        int partitionCount() {
            return partitions.size();
        }
    }

    static PartitionRepository createRangeRepository() {
        PartitionRepository repository =
            new PartitionRepository(Strategy.RANGE);

        repository.register(new Partition(
            "orders_q1",
            Strategy.RANGE,
            new RangePolicy(0, 1000),
            PartitionStatus.ACTIVE
        ));

        repository.register(new Partition(
            "orders_q2",
            Strategy.RANGE,
            new RangePolicy(1000, 2000),
            PartitionStatus.ACTIVE
        ));

        repository.register(new Partition(
            "orders_q3",
            Strategy.RANGE,
            new RangePolicy(2000, 3000),
            PartitionStatus.ACTIVE
        ));

        repository.register(new Partition(
            "orders_default",
            Strategy.RANGE,
            null,
            PartitionStatus.DEFAULT
        ));

        return repository;
    }

    static PartitionRepository createListRepository() {
        PartitionRepository repository =
            new PartitionRepository(Strategy.LIST);

        repository.register(new Partition(
            "north",
            Strategy.LIST,
            new ListPolicy(Set.of(1L, 2L, 3L)),
            PartitionStatus.ACTIVE
        ));

        repository.register(new Partition(
            "south",
            Strategy.LIST,
            new ListPolicy(Set.of(4L, 5L, 6L)),
            PartitionStatus.ACTIVE
        ));

        repository.register(new Partition(
            "other",
            Strategy.LIST,
            null,
            PartitionStatus.DEFAULT
        ));

        return repository;
    }

    static PartitionRepository createHashRepository() {
        PartitionRepository repository =
            new PartitionRepository(Strategy.HASH);

        for (int remainder = 0; remainder < 4; remainder++) {
            repository.register(new Partition(
                "tenant_" + remainder,
                Strategy.HASH,
                new HashPolicy(4, remainder),
                PartitionStatus.ACTIVE
            ));
        }

        return repository;
    }

    static DataRecord record(long id, long key, String payload) {
        return new DataRecord(id, key, payload, Instant.now());
    }

    static void demonstrate() {
        System.out.println("RANGE PARTITIONING");

        PartitionRepository ranges = createRangeRepository();

        ranges.insertBatch(List.of(
            record(1, 100, "Order A"),
            record(2, 1100, "Order B"),
            record(3, 2100, "Order C"),
            record(4, 3500, "Order D")
        ));

        QueryPlan plan = ranges.planRangeQuery(900, 2200);

        System.out.println("Query plan: " + plan);

        List<DataRecord> selected = ranges.query(
            plan,
            r -> r.partitionKey() >= 900 &&
                r.partitionKey() < 2200
        );

        selected.forEach(System.out::println);

        System.out.println("\nLIST PARTITIONING");

        PartitionRepository lists = createListRepository();

        lists.insertBatch(List.of(
            record(11, 1, "Delhi"),
            record(12, 2, "Lucknow"),
            record(13, 4, "Chennai"),
            record(14, 99, "Goa")
        ));

        lists.statistics().forEach(System.out::println);

        System.out.println("\nHASH PARTITIONING");

        PartitionRepository hashes = createHashRepository();

        for (long tenant = 101; tenant <= 108; tenant++) {
            hashes.insert(record(
                tenant,
                tenant,
                "Tenant information"
            ));
        }

        hashes.statistics().forEach(System.out::println);

        System.out.println("\nRECORD MIGRATION");

        System.out.println(
            "Tenant 101 moved to: " + hashes.move(101, 205)
        );

        System.out.println("Delete tenant 102: " + hashes.delete(102));

        System.out.println("\nREPOSITORY VALIDATION");

        try {
            hashes.insert(record(101, 500, "Duplicate"));
        } catch (PartitionException exception) {
            System.out.println(exception.getMessage());
        }

        try {
            ranges.register(new Partition(
                "overlap",
                Strategy.RANGE,
                new RangePolicy(500, 1500),
                PartitionStatus.ACTIVE
            ));
        } catch (PartitionException exception) {
            System.out.println(exception.getMessage());
        }

        System.out.println("\nFINAL STATISTICS");

        Map<Strategy, Integer> totals =
            new EnumMap<>(Strategy.class);

        totals.put(Strategy.RANGE, ranges.partitionCount());
        totals.put(Strategy.LIST, lists.partitionCount());
        totals.put(Strategy.HASH, hashes.partitionCount());

        totals.forEach((strategy, count) ->
            System.out.println(strategy + ": " + count + " partitions")
        );
    }

    public static void main(String[] args) {
        try {
            demonstrate();
        } catch (RuntimeException exception) {
            System.err.println(
                "Repository operation failed: " + exception.getMessage()
            );

            System.exit(1);
        }
    }
}
