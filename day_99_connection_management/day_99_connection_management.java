import java.time.Duration;
import java.time.Instant;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.Condition;
import java.util.concurrent.locks.ReentrantLock;

public class ConnectionManagement {

    enum State {
        IDLE,
        ACTIVE,
        CLOSED
    }

    enum Health {
        HEALTHY,
        UNHEALTHY
    }

    static final class PoolException extends RuntimeException {
        PoolException(String message) {
            super(message);
        }
    }

    record PoolConfig(
        int minSize,
        int maxSize,
        Duration acquireTimeout,
        Duration idleTimeout,
        Duration maxLifetime,
        int maxWaiters
    ) {
        PoolConfig {
            if (
                minSize < 0 ||
                maxSize < 1 ||
                minSize > maxSize
            ) {
                throw new IllegalArgumentException(
                    "Invalid pool capacity"
                );
            }

            Objects.requireNonNull(acquireTimeout);
            Objects.requireNonNull(idleTimeout);
            Objects.requireNonNull(maxLifetime);

            if (
                acquireTimeout.isZero() ||
                acquireTimeout.isNegative() ||
                idleTimeout.isZero() ||
                idleTimeout.isNegative() ||
                maxLifetime.isZero() ||
                maxLifetime.isNegative() ||
                maxWaiters < 0
            ) {
                throw new IllegalArgumentException(
                    "Invalid timeout or waiter configuration"
                );
            }
        }
    }

    static final class Connection {
        private final UUID id = UUID.randomUUID();
        private final Instant createdAt = Instant.now();

        private Instant lastUsedAt = Instant.now();
        private State state = State.IDLE;
        private Health health = Health.HEALTHY;
        private long usageCount;

        UUID id() {
            return id;
        }

        synchronized boolean isValid() {
            return health == Health.HEALTHY
                && state != State.CLOSED;
        }

        synchronized void activate() {
            if (!isValid() || state != State.IDLE) {
                throw new PoolException(
                    "Connection cannot be activated"
                );
            }

            state = State.ACTIVE;
            lastUsedAt = Instant.now();
        }

        synchronized void execute(String query) {
            if (state != State.ACTIVE || !isValid()) {
                throw new PoolException(
                    "Connection is not usable"
                );
            }

            if (query == null || query.isBlank()) {
                throw new IllegalArgumentException(
                    "Query cannot be empty"
                );
            }

            usageCount++;
            lastUsedAt = Instant.now();
        }

        synchronized void release() {
            if (state != State.ACTIVE) {
                throw new PoolException(
                    "Connection is not active"
                );
            }

            state = State.IDLE;
            lastUsedAt = Instant.now();
        }

        synchronized void invalidate() {
            health = Health.UNHEALTHY;
        }

        synchronized void close() {
            state = State.CLOSED;
            health = Health.UNHEALTHY;
        }

        synchronized boolean expired(PoolConfig config) {
            Instant now = Instant.now();

            return Duration.between(
                createdAt,
                now
            ).compareTo(config.maxLifetime()) > 0
                || Duration.between(
                    lastUsedAt,
                    now
                ).compareTo(config.idleTimeout()) > 0;
        }

        synchronized long usageCount() {
            return usageCount;
        }
    }

    record Metrics(
        long created,
        long destroyed,
        long acquired,
        long failed,
        int active,
        int idle,
        int waiting,
        int peakActive
    ) {}

    static final class ConnectionPool implements AutoCloseable {
        private final PoolConfig config;

        private final Deque<Connection> idle =
            new ArrayDeque<>();

        private final Map<UUID, Connection> active =
            new HashMap<>();

        private final ReentrantLock lock =
            new ReentrantLock();

        private final Condition connectionAvailable =
            lock.newCondition();

        private final AtomicInteger total =
            new AtomicInteger();

        private final AtomicBoolean closed =
            new AtomicBoolean(false);

        private long created;
        private long destroyed;
        private long acquired;
        private long failed;
        private int peakActive;
        private int waiting;

        ConnectionPool(PoolConfig config) {
            this.config = config;

            lock.lock();

            try {
                for (int i = 0; i < config.minSize(); i++) {
                    idle.add(createConnection());
                }
            } finally {
                lock.unlock();
            }
        }

        private Connection createConnection() {
            if (total.get() >= config.maxSize()) {
                throw new PoolException(
                    "Maximum capacity reached"
                );
            }

            total.incrementAndGet();
            created++;

            return new Connection();
        }

        private void destroy(Connection connection) {
            connection.close();
            total.decrementAndGet();
            destroyed++;
        }

        private void replenish() {
            while (
                total.get() < config.minSize() &&
                total.get() < config.maxSize()
            ) {
                idle.add(createConnection());
            }
        }

        private Connection takeIdle() {
            while (!idle.isEmpty()) {
                Connection connection = idle.removeFirst();

                if (
                    !connection.isValid() ||
                    connection.expired(config)
                ) {
                    destroy(connection);
                    continue;
                }

                return connection;
            }

            return null;
        }

        Connection acquire() throws InterruptedException {
            long remaining =
                config.acquireTimeout().toNanos();

            lock.lockInterruptibly();

            try {
                if (closed.get()) {
                    throw new PoolException("Pool is closed");
                }

                long start = System.nanoTime();

                while (true) {
                    Connection connection = takeIdle();

                    if (
                        connection == null &&
                        total.get() < config.maxSize()
                    ) {
                        connection = createConnection();
                    }

                    if (connection != null) {
                        connection.activate();

                        active.put(connection.id(), connection);

                        acquired++;

                        peakActive = Math.max(
                            peakActive,
                            active.size()
                        );

                        return connection;
                    }

                    if (remaining <= 0) {
                        failed++;

                        throw new PoolException(
                            "Connection acquisition timed out"
                        );
                    }

                    if (waiting >= config.maxWaiters()) {
                        failed++;

                        throw new PoolException(
                            "Maximum waiting queue reached"
                        );
                    }

                    waiting++;

                    try {
                        remaining = connectionAvailable.awaitNanos(
                            remaining
                        );
                    } finally {
                        waiting--;
                    }

                    if (closed.get()) {
                        throw new PoolException(
                            "Pool closed while waiting"
                        );
                    }
                }

            } finally {
                lock.unlock();
            }
        }

        void release(Connection connection) {
            Objects.requireNonNull(connection);

            lock.lock();

            try {
                Connection tracked = active.remove(connection.id());

                if (tracked != connection) {
                    throw new PoolException(
                        "Connection ownership violation"
                    );
                }

                if (
                    closed.get() ||
                    !connection.isValid() ||
                    connection.expired(config)
                ) {
                    destroy(connection);
                } else {
                    connection.release();
                    idle.addLast(connection);
                }

                if (!closed.get()) {
                    replenish();
                }

                connectionAvailable.signal();

            } finally {
                lock.unlock();
            }
        }

        <T> T execute(Callable<T> operation)
            throws Exception {

            Connection connection = acquire();

            try {
                return operation.call();
            } finally {
                release(connection);
            }
        }

        void invalidate(UUID connectionId) {
            lock.lock();

            try {
                Connection connection = active.get(connectionId);

                if (connection == null) {
                    for (Connection candidate : idle) {
                        if (candidate.id().equals(connectionId)) {
                            candidate.invalidate();
                            return;
                        }
                    }

                    throw new PoolException(
                        "Connection not found"
                    );
                }

                connection.invalidate();

            } finally {
                lock.unlock();
            }
        }

        void maintenance() {
            lock.lock();

            try {
                if (closed.get()) return;

                Deque<Connection> retained =
                    new ArrayDeque<>();

                while (!idle.isEmpty()) {
                    Connection connection = idle.removeFirst();

                    if (
                        !connection.isValid() ||
                        connection.expired(config)
                    ) {
                        destroy(connection);
                    } else {
                        retained.addLast(connection);
                    }
                }

                idle.addAll(retained);
                replenish();
                connectionAvailable.signalAll();

            } finally {
                lock.unlock();
            }
        }

        Metrics metrics() {
            lock.lock();

            try {
                return new Metrics(
                    created,
                    destroyed,
                    acquired,
                    failed,
                    active.size(),
                    idle.size(),
                    waiting,
                    peakActive
                );
            } finally {
                lock.unlock();
            }
        }

        @Override
        public void close() {
            lock.lock();

            try {
                if (!closed.compareAndSet(false, true)) {
                    return;
                }

                while (!idle.isEmpty()) {
                    destroy(idle.removeFirst());
                }

                for (Connection connection : active.values()) {
                    connection.invalidate();
                }

                connectionAvailable.signalAll();

            } finally {
                lock.unlock();
            }
        }
    }

    interface ConnectionPolicy {
        boolean permits(String database, String application);
    }

    record DatabasePolicy(
        String database,
        int maximumConnections,
        Set<String> authorizedApplications
    ) implements ConnectionPolicy {

        DatabasePolicy {
            if (
                database == null ||
                database.isBlank() ||
                maximumConnections < 1
            ) {
                throw new IllegalArgumentException(
                    "Invalid database policy"
                );
            }

            authorizedApplications = Set.copyOf(
                authorizedApplications
            );
        }

        @Override
        public boolean permits(
            String requestedDatabase,
            String application
        ) {
            return database.equals(requestedDatabase)
                && authorizedApplications.contains(application);
        }
    }

    static final class EnterpriseConnectionService {
        private final Map<String, ConnectionPool> pools =
            new HashMap<>();

        private final Map<String, ConnectionPolicy> policies =
            new HashMap<>();

        void register(
            String database,
            PoolConfig config,
            ConnectionPolicy policy
        ) {
            if (pools.containsKey(database)) {
                throw new PoolException(
                    "Database already registered"
                );
            }

            pools.put(
                database,
                new ConnectionPool(config)
            );

            policies.put(database, policy);
        }

        ConnectionPool getAuthorizedPool(
            String database,
            String application
        ) {
            ConnectionPolicy policy = policies.get(database);

            if (
                policy == null ||
                !policy.permits(database, application)
            ) {
                throw new SecurityException(
                    "Application is not authorized"
                );
            }

            return pools.get(database);
        }

        void shutdown() {
            pools.values().forEach(ConnectionPool::close);
        }
    }

    static void testPool() throws Exception {
        PoolConfig config = new PoolConfig(
            1,
            2,
            Duration.ofMillis(100),
            Duration.ofMinutes(1),
            Duration.ofMinutes(5),
            10
        );

        ConnectionPool pool = new ConnectionPool(config);

        Connection first = pool.acquire();
        Connection second = pool.acquire();

        boolean timeoutDetected = false;

        try {
            pool.acquire();
        } catch (PoolException exception) {
            timeoutDetected = true;
        }

        if (!timeoutDetected) {
            throw new AssertionError("Timeout test failed");
        }

        pool.release(first);
        pool.release(second);

        Connection connection = pool.acquire();
        connection.execute("SELECT 1");
        pool.release(connection);

        if (pool.metrics().active() != 0) {
            throw new AssertionError("Connection leak detected");
        }

        pool.close();

        try {
            pool.acquire();
            throw new AssertionError("Closed pool accepted request");
        } catch (PoolException expected) {
            // Expected closed-pool rejection.
        }

        System.out.println("Java 17 pool tests passed.");
    }

    public static void main(String[] args) {
        EnterpriseConnectionService service =
            new EnterpriseConnectionService();

        Set<String> authorizedApplications = new HashSet<>(
            Set.of("inventory-api", "analytics-service")
        );

        DatabasePolicy policy = new DatabasePolicy(
            "production",
            5,
            authorizedApplications
        );

        PoolConfig config = new PoolConfig(
            2,
            5,
            Duration.ofSeconds(2),
            Duration.ofMinutes(1),
            Duration.ofMinutes(5),
            50
        );

        service.register("production", config, policy);

        ExecutorService executor =
            Executors.newFixedThreadPool(10);

        try {
            ConnectionPool pool = service.getAuthorizedPool(
                "production",
                "inventory-api"
            );

            List<Callable<String>> tasks = new ArrayList<>();

            for (int i = 0; i < 12; i++) {
                final int taskId = i;

                tasks.add(() -> {
                    Connection connection = pool.acquire();

                    try {
                        connection.execute(
                            "SELECT inventory_" + taskId
                        );

                        Thread.sleep(50);

                        return "Task " + taskId + " completed";
                    } finally {
                        pool.release(connection);
                    }
                });
            }

            List<Future<String>> results =
                executor.invokeAll(tasks);

            for (Future<String> result : results) {
                try {
                    System.out.println(result.get());
                } catch (Exception exception) {
                    System.err.println(
                        "Task failed: " + exception.getMessage()
                    );
                }
            }

            pool.maintenance();

            System.out.println("\nPool metrics:");
            System.out.println(pool.metrics());

            try {
                service.getAuthorizedPool(
                    "production",
                    "unauthorized-client"
                );

                throw new AssertionError(
                    "Unauthorized access was accepted"
                );

            } catch (SecurityException expected) {
                System.out.println(
                    "Unauthorized application rejected."
                );
            }

            testPool();

        } catch (InterruptedException exception) {
            Thread.currentThread().interrupt();
            System.err.println("Application interrupted.");

        } catch (Exception exception) {
            System.err.println(
                "Application failure: " + exception.getMessage()
            );

        } finally {
            executor.shutdown();

            try {
                if (!executor.awaitTermination(5, TimeUnit.SECONDS)) {
                    executor.shutdownNow();
                }
            } catch (InterruptedException exception) {
                executor.shutdownNow();
                Thread.currentThread().interrupt();
            }

            service.shutdown();
        }
    }
}
