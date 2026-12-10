import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.locks.ReentrantLock;
import java.util.stream.Collectors;

/*
 * Read/Write Optimization: Enterprise Workload Separation.
 *
 * Java 17.
 *
 * Enterprise features:
 * - Explicit domain records and interfaces.
 * - Primary and replica abstractions.
 * - Read consistency policies.
 * - Weighted replica routing.
 * - Approval-independent workload governance.
 * - Optimistic concurrency.
 * - Idempotent transaction processing.
 * - Replica synchronization.
 * - Failure handling.
 * - Concurrent request execution.
 * - Operational reporting.
 */

public class ReadWriteOptimization {

    enum Consistency {
        STRONG,
        BOUNDED,
        EVENTUAL,
        READ_YOUR_WRITES
    }

    enum NodeRole {
        PRIMARY,
        REPLICA
    }

    enum NodeStatus {
        HEALTHY,
        DEGRADED,
        OFFLINE
    }

    static class DatabaseException extends RuntimeException {
        DatabaseException(String message) {
            super(message);
        }
    }

    static class ValidationException extends DatabaseException {
        ValidationException(String message) {
            super(message);
        }
    }

    static class VersionConflictException extends DatabaseException {
        VersionConflictException(String message) {
            super(message);
        }
    }

    static class ReplicaUnavailableException extends DatabaseException {
        ReplicaUnavailableException(String message) {
            super(message);
        }
    }

    record CustomerTransaction(
        long id,
        String customer,
        double amount,
        long version,
        Instant createdAt
    ) {
        CustomerTransaction {
            Objects.requireNonNull(customer);
            Objects.requireNonNull(createdAt);

            if (id <= 0 || version <= 0) {
                throw new ValidationException(
                    "Invalid transaction identity."
                );
            }

            if (customer.isBlank() || customer.length() > 100) {
                throw new ValidationException(
                    "Invalid customer name."
                );
            }

            if (!Double.isFinite(amount) ||
                amount <= 0 ||
                amount > 1_000_000_000) {
                throw new ValidationException(
                    "Invalid transaction amount."
                );
            }
        }
    }

    record ReadRequest(
        long recordId,
        Consistency consistency,
        long maximumLag,
        long lastWriteVersion,
        boolean allowFallback
    ) {
        ReadRequest {
            if (recordId <= 0 ||
                maximumLag < 0 ||
                lastWriteVersion < 0) {
                throw new ValidationException(
                    "Invalid read request."
                );
            }

            Objects.requireNonNull(consistency);
        }
    }

    record ReadResult(
        CustomerTransaction transaction,
        String sourceNode,
        boolean fallback,
        long sourceVersion
    ) {}

    record NodeSnapshot(
        String name,
        NodeRole role,
        NodeStatus status,
        long version,
        long lag
    ) {}

    record WorkloadReport(
        long reads,
        long writes,
        long primaryReads,
        long replicaReads,
        long fallbacks,
        long staleReads,
        double replicaReadPercentage,
        double averageLatencyMs
    ) {}

    interface DatabaseEndpoint {
        String name();

        NodeRole role();

        NodeStatus status();

        long appliedVersion();

        boolean available();

        Optional<CustomerTransaction> find(long id);
    }

    static final class DatabaseNode implements DatabaseEndpoint {

        private final String name;
        private final NodeRole role;
        private final int weight;

        private volatile NodeStatus status = NodeStatus.HEALTHY;
        private volatile long appliedVersion = 0;
        private volatile long lastHeartbeat =
            System.currentTimeMillis();

        private final ConcurrentHashMap<Long, CustomerTransaction>
            records = new ConcurrentHashMap<>();

        DatabaseNode(String name, NodeRole role, int weight) {
            this.name = name;
            this.role = role;
            this.weight = weight;
        }

        @Override
        public String name() {
            return name;
        }

        @Override
        public NodeRole role() {
            return role;
        }

        @Override
        public NodeStatus status() {
            return status;
        }

        @Override
        public long appliedVersion() {
            return appliedVersion;
        }

        @Override
        public boolean available() {
            return status == NodeStatus.HEALTHY &&
                System.currentTimeMillis() - lastHeartbeat < 60_000;
        }

        @Override
        public Optional<CustomerTransaction> find(long id) {
            return Optional.ofNullable(records.get(id));
        }

        void updateStatus(NodeStatus newStatus) {
            status = Objects.requireNonNull(newStatus);

            if (newStatus != NodeStatus.OFFLINE) {
                heartbeat();
            }
        }

        void heartbeat() {
            lastHeartbeat = System.currentTimeMillis();
        }

        int weight() {
            return weight;
        }

        void apply(CustomerTransaction transaction) {
            records.put(transaction.id(), transaction);
            appliedVersion = Math.max(
                appliedVersion,
                transaction.version()
            );
            heartbeat();
        }

        void synchronize(
            Map<Long, CustomerTransaction> snapshot,
            long version
        ) {
            records.clear();
            records.putAll(snapshot);
            appliedVersion = version;
            heartbeat();
        }
    }

    static final class WorkloadMetrics {

        private long reads;
        private long writes;
        private long primaryReads;
        private long replicaReads;
        private long fallbacks;
        private long staleReads;
        private long totalLatencyNanos;

        synchronized void recordRead(
            NodeRole role,
            boolean fallback,
            boolean stale,
            long elapsedNanos
        ) {
            reads++;

            if (role == NodeRole.PRIMARY) {
                primaryReads++;
            } else {
                replicaReads++;
            }

            if (fallback) fallbacks++;
            if (stale) staleReads++;

            totalLatencyNanos += elapsedNanos;
        }

        synchronized void recordWrite(long elapsedNanos) {
            writes++;
            totalLatencyNanos += elapsedNanos;
        }

        synchronized WorkloadReport report() {
            long total = primaryReads + replicaReads;

            double percentage = total == 0
                ? 0
                : 100.0 * replicaReads / total;

            long operations = reads + writes;

            double averageLatency = operations == 0
                ? 0
                : totalLatencyNanos / 1_000_000.0 / operations;

            return new WorkloadReport(
                reads,
                writes,
                primaryReads,
                replicaReads,
                fallbacks,
                staleReads,
                percentage,
                averageLatency
            );
        }
    }

    static final class RepositoryService {

        private final DatabaseNode primary =
            new DatabaseNode("primary-01", NodeRole.PRIMARY, 1);

        private final List<DatabaseNode> replicas = List.of(
            new DatabaseNode("replica-01", NodeRole.REPLICA, 3),
            new DatabaseNode("replica-02", NodeRole.REPLICA, 2),
            new DatabaseNode("replica-03", NodeRole.REPLICA, 1)
        );

        private final Map<String, CustomerTransaction> idempotency =
            new HashMap<>();

        private final AtomicLong nextId = new AtomicLong(1);
        private final ReentrantLock writeLock = new ReentrantLock();

        private final WorkloadMetrics metrics = new WorkloadMetrics();

        private long version;
        private int rotation;

        CustomerTransaction write(
            String customer,
            double amount,
            String idempotencyKey,
            Long expectedVersion
        ) {
            long started = System.nanoTime();

            if (customer == null ||
                customer.isBlank() ||
                customer.length() > 100) {
                throw new ValidationException("Invalid customer.");
            }

            if (!Double.isFinite(amount) ||
                amount <= 0 ||
                amount > 1_000_000_000) {
                throw new ValidationException("Invalid amount.");
            }

            if (idempotencyKey == null ||
                idempotencyKey.isBlank() ||
                idempotencyKey.length() > 128) {
                throw new ValidationException(
                    "Invalid idempotency key."
                );
            }

            writeLock.lock();

            try {
                CustomerTransaction existing =
                    idempotency.get(idempotencyKey);

                if (existing != null) {
                    if (!existing.customer().equals(customer) ||
                        existing.amount() != amount) {
                        throw new ValidationException(
                            "Idempotency key conflict."
                        );
                    }

                    return existing;
                }

                if (!primary.available()) {
                    throw new DatabaseException(
                        "Primary is unavailable."
                    );
                }

                if (expectedVersion != null &&
                    expectedVersion != version) {
                    throw new VersionConflictException(
                        "Optimistic concurrency conflict."
                    );
                }

                CustomerTransaction transaction =
                    new CustomerTransaction(
                        nextId.getAndIncrement(),
                        customer.trim(),
                        amount,
                        ++version,
                        Instant.now()
                    );

                primary.apply(transaction);
                idempotency.put(idempotencyKey, transaction);

                return transaction;
            } finally {
                metrics.recordWrite(
                    System.nanoTime() - started
                );
                writeLock.unlock();
            }
        }

        int synchronizeReplicas(String replicaName) {
            writeLock.lock();

            try {
                Map<Long, CustomerTransaction> snapshot =
                    Map.copyOf(primaryRecords());

                int updated = 0;

                for (DatabaseNode replica : replicas) {
                    if (replicaName != null &&
                        !replica.name().equals(replicaName)) {
                        continue;
                    }

                    if (replica.status() == NodeStatus.OFFLINE) {
                        continue;
                    }

                    replica.synchronize(snapshot, version);
                    updated++;
                }

                if (replicaName != null &&
                    replicas.stream().noneMatch(
                        node -> node.name().equals(replicaName)
                    )) {
                    throw new ValidationException(
                        "Unknown replica."
                    );
                }

                return updated;
            } finally {
                writeLock.unlock();
            }
        }

        private Map<Long, CustomerTransaction> primaryRecords() {
            Map<Long, CustomerTransaction> result =
                new HashMap<>();

            for (long id = 1; id < nextId.get(); id++) {
                primary.find(id).ifPresent(
                    transaction -> result.put(id, transaction)
                );
            }

            return result;
        }

        private DatabaseNode chooseReplica(long minimumVersion) {
            List<DatabaseNode> eligible = replicas.stream()
                .filter(DatabaseNode::available)
                .filter(node ->
                    node.appliedVersion() >= minimumVersion
                )
                .toList();

            if (eligible.isEmpty()) {
                return null;
            }

            int totalWeight = eligible.stream()
                .mapToInt(DatabaseNode::weight)
                .sum();

            rotation = (rotation + 1) % totalWeight;

            int position = rotation;

            for (DatabaseNode node : eligible) {
                if (position < node.weight()) {
                    return node;
                }

                position -= node.weight();
            }

            return eligible.get(eligible.size() - 1);
        }

        ReadResult read(ReadRequest request) {
            long started = System.nanoTime();

            DatabaseNode selected = null;

            if (request.consistency() == Consistency.STRONG) {
                selected = primary;
            } else {
                long minimumVersion = switch (
                    request.consistency()
                ) {
                    case BOUNDED -> Math.max(
                        0,
                        version - request.maximumLag()
                    );
                    case READ_YOUR_WRITES ->
                        request.lastWriteVersion();
                    case EVENTUAL, STRONG -> 0;
                };

                selected = chooseReplica(minimumVersion);
            }

            boolean fallback = false;

            if (selected == null) {
                if (!request.allowFallback()) {
                    throw new ReplicaUnavailableException(
                        "No replica meets consistency requirements."
                    );
                }

                if (!primary.available()) {
                    throw new DatabaseException(
                        "Primary is unavailable."
                    );
                }

                selected = primary;
                fallback = true;
            }

            if (!selected.available()) {
                throw new DatabaseException(
                    "Selected endpoint is unavailable."
                );
            }

            Optional<CustomerTransaction> result =
                selected.find(request.recordId());

            boolean stale = result.isPresent() &&
                result.get().version() < version;

            metrics.recordRead(
                selected.role(),
                fallback,
                stale,
                System.nanoTime() - started
            );

            return new ReadResult(
                result.orElse(null),
                selected.name(),
                fallback,
                selected.appliedVersion()
            );
        }

        void changeNodeStatus(
            String nodeName,
            NodeStatus status
        ) {
            if (primary.name().equals(nodeName)) {
                primary.updateStatus(status);
                return;
            }

            for (DatabaseNode replica : replicas) {
                if (replica.name().equals(nodeName)) {
                    replica.updateStatus(status);
                    return;
                }
            }

            throw new ValidationException("Unknown node.");
        }

        List<NodeSnapshot> healthReport() {
            List<DatabaseNode> nodes = new ArrayList<>();
            nodes.add(primary);
            nodes.addAll(replicas);

            return nodes.stream()
                .map(node -> new NodeSnapshot(
                    node.name(),
                    node.role(),
                    node.status(),
                    node.appliedVersion(),
                    node.role() == NodeRole.REPLICA
                        ? version - node.appliedVersion()
                        : 0
                ))
                .collect(Collectors.toList());
        }

        WorkloadReport workloadReport() {
            return metrics.report();
        }
    }

    static void require(boolean condition, String message) {
        if (!condition) {
            throw new IllegalStateException(
                "Test failed: " + message
            );
        }
    }

    public static void main(String[] args) {

        RepositoryService service = new RepositoryService();

        System.out.println(
            "ENTERPRISE READ/WRITE OPTIMIZATION ENGINE\n"
        );

        try {
            CustomerTransaction first = service.write(
                "Northwind Ltd",
                12500.50,
                "order-001",
                null
            );

            CustomerTransaction retry = service.write(
                "Northwind Ltd",
                12500.50,
                "order-001",
                null
            );

            require(
                first.id() == retry.id(),
                "Idempotent retry"
            );

            // Strong reads are always served by the primary.
            ReadResult strong = service.read(
                new ReadRequest(
                    first.id(),
                    Consistency.STRONG,
                    0,
                    0,
                    true
                )
            );

            require(
                strong.transaction() != null &&
                    strong.sourceNode().equals("primary-01"),
                "Strong consistency"
            );

            // Replica data is not available before synchronization.
            ReadResult initialEventual = service.read(
                new ReadRequest(
                    first.id(),
                    Consistency.EVENTUAL,
                    0,
                    0,
                    true
                )
            );

            require(
                initialEventual.transaction() == null,
                "Initial replication lag"
            );

            service.synchronizeReplicas(null);

            ReadResult eventual = service.read(
                new ReadRequest(
                    first.id(),
                    Consistency.EVENTUAL,
                    0,
                    0,
                    true
                )
            );

            require(
                eventual.transaction() != null,
                "Eventual read"
            );

            ReadResult bounded = service.read(
                new ReadRequest(
                    first.id(),
                    Consistency.BOUNDED,
                    0,
                    0,
                    false
                )
            );

            require(
                bounded.transaction() != null,
                "Bounded consistency"
            );

            ReadResult readYourWrites = service.read(
                new ReadRequest(
                    first.id(),
                    Consistency.READ_YOUR_WRITES,
                    0,
                    first.version(),
                    false
                )
            );

            require(
                readYourWrites.transaction() != null,
                "Read-your-writes consistency"
            );

            CustomerTransaction second = service.write(
                "Contoso Ltd",
                4500,
                "order-002",
                null
            );

            // No replica has yet applied the second transaction.
            try {
                service.read(
                    new ReadRequest(
                        second.id(),
                        Consistency.BOUNDED,
                        0,
                        0,
                        false
                    )
                );

                throw new IllegalStateException(
                    "Stale replica incorrectly accepted."
                );
            } catch (ReplicaUnavailableException expected) {
                System.out.println(
                    "Replication lag correctly detected."
                );
            }

            service.synchronizeReplicas("replica-02");

            ReadResult synchronizedResult = service.read(
                new ReadRequest(
                    second.id(),
                    Consistency.BOUNDED,
                    0,
                    0,
                    false
                )
            );

            require(
                synchronizedResult.transaction() != null,
                "Replica synchronization"
            );

            // A replica failure does not prevent writes.
            service.changeNodeStatus(
                "replica-01",
                NodeStatus.OFFLINE
            );

            CustomerTransaction third = service.write(
                "Fabrikam Ltd",
                900,
                "order-003",
                null
            );

            require(
                third.id() > second.id(),
                "Write after replica failure"
            );

            // Optimistic concurrency.
            try {
                service.write(
                    "Conflict Ltd",
                    100,
                    "order-004",
                    1L
                );

                throw new IllegalStateException(
                    "Version conflict not detected."
                );
            } catch (VersionConflictException expected) {
                System.out.println(
                    "Optimistic concurrency conflict detected."
                );
            }

            // Input validation.
            try {
                service.write(
                    "",
                    100,
                    "invalid-001",
                    null
                );

                throw new IllegalStateException(
                    "Invalid customer accepted."
                );
            } catch (ValidationException expected) {
                System.out.println(
                    "Invalid input correctly rejected."
                );
            }

            // Demonstrate concurrent read execution.
            List<CompletableFuture<ReadResult>> requests =
                List.of(1L, 2L, 3L).stream()
                    .map(id -> CompletableFuture.supplyAsync(
                        () -> service.read(
                            new ReadRequest(
                                id,
                                Consistency.EVENTUAL,
                                0,
                                0,
                                true
                            )
                        )
                    ))
                    .toList();

            CompletableFuture.allOf(
                requests.toArray(CompletableFuture[]::new)
            ).join();

            System.out.println("\nConcurrent reads:");

            requests.forEach(request -> {
                ReadResult result = request.join();

                System.out.println(
                    "Source=" + result.sourceNode() +
                    ", record=" +
                    (result.transaction() == null
                        ? "not found"
                        : result.transaction().id())
                );
            });

            System.out.println("\nNode health:");

            service.healthReport().forEach(System.out::println);

            System.out.println("\nWorkload report:");
            System.out.println(service.workloadReport());

            System.out.println(
                "\nAll Java 17 tests passed."
            );

        } catch (DatabaseException error) {
            System.err.println(
                "Database operation failed: " + error.getMessage()
            );
            System.exitCode = 1;
        } catch (Exception error) {
            System.err.println(
                "Execution failed: " + error.getMessage()
            );
            System.exitCode = 1;
        }
    }
}
