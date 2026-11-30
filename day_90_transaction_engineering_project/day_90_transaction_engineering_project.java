import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.EnumMap;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.locks.ReentrantLock;

/**
 * Transaction Engineering Project.
 *
 * Enterprise transaction workload simulation.
 *
 * Capabilities:
 * - Transaction lifecycle management
 * - Atomic account transfers
 * - Explicit transaction state transitions
 * - Deadlock-safe locking
 * - Optimistic version validation
 * - Retry and failure classification
 * - Concurrent execution
 * - Immutable transaction records
 * - Financial consistency verification
 * - Operational reporting
 *
 * Java 17, standard library only.
 */
public class TransactionEngineering {

    enum Status {
        PENDING,
        COMMITTED,
        ROLLED_BACK,
        FAILED
    }

    enum IsolationLevel {
        READ_COMMITTED,
        REPEATABLE_READ,
        SERIALIZABLE
    }

    record TransactionRequest(
        String sourceId,
        String destinationId,
        long amountMinorUnits,
        String idempotencyKey
    ) {
        TransactionRequest {
            Objects.requireNonNull(sourceId);
            Objects.requireNonNull(destinationId);
            Objects.requireNonNull(idempotencyKey);

            if (sourceId.isBlank() || destinationId.isBlank()) {
                throw new IllegalArgumentException(
                    "Account identifiers cannot be blank"
                );
            }

            if (sourceId.equals(destinationId)) {
                throw new IllegalArgumentException(
                    "Self-transfer prohibited"
                );
            }

            if (amountMinorUnits <= 0) {
                throw new IllegalArgumentException(
                    "Amount must be positive"
                );
            }

            if (
                idempotencyKey.length() < 8 ||
                idempotencyKey.length() > 128
            ) {
                throw new IllegalArgumentException(
                    "Invalid idempotency key"
                );
            }
        }
    }

    record TransactionResult(
        String transactionId,
        String sourceId,
        String destinationId,
        long amountMinorUnits,
        Status status,
        int retries,
        long latencyNanos,
        String error
    ) {}

    record WorkloadMetrics(
        int submitted,
        int workers,
        long elapsedNanos,
        double throughput,
        Map<Status, Long> statusCounts,
        double averageLatencyMs,
        double maximumLatencyMs
    ) {}

    static final class Account {
        private final String id;
        private long balance;
        private long version;
        private final ReentrantLock lock = new ReentrantLock();

        Account(String id, long initialBalance) {
            if (
                id == null ||
                id.isBlank() ||
                initialBalance < 0
            ) {
                throw new IllegalArgumentException(
                    "Invalid account"
                );
            }

            this.id = id;
            this.balance = initialBalance;
        }

        String id() {
            return id;
        }

        long balance() {
            return balance;
        }
    }

    static final class TransactionException
        extends RuntimeException {

        TransactionException(String message) {
            super(message);
        }
    }

    static final class InsufficientFundsException
        extends TransactionException {

        InsufficientFundsException(String message) {
            super(message);
        }
    }

    static final class AccountRepository {
        private final Map<String, Account> accounts =
            new ConcurrentHashMap<>();

        void add(Account account) {
            if (
                accounts.putIfAbsent(account.id(), account) != null
            ) {
                throw new IllegalArgumentException(
                    "Duplicate account: " + account.id()
                );
            }
        }

        Account find(String id) {
            Account account = accounts.get(id);

            if (account == null) {
                throw new TransactionException(
                    "Account not found: " + id
                );
            }

            return account;
        }

        List<Account> all() {
            return new ArrayList<>(accounts.values());
        }
    }

    static final class TransactionService {
        private final AccountRepository repository;
        private final AtomicLong sequence = new AtomicLong();

        private final Map<String, TransactionResult> idempotency =
            new ConcurrentHashMap<>();

        private final Map<String, TransactionRequest> requests =
            new ConcurrentHashMap<>();

        private final List<TransactionResult> history =
            Collections.synchronizedList(new ArrayList<>());

        private final int maxRetries;

        TransactionService(
            AccountRepository repository,
            int maxRetries
        ) {
            this.repository = repository;

            if (maxRetries < 0) {
                throw new IllegalArgumentException(
                    "Negative retry count"
                );
            }

            this.maxRetries = maxRetries;
        }

        TransactionResult execute(TransactionRequest request) {
            TransactionResult previous =
                idempotency.get(request.idempotencyKey());

            if (previous != null) {
                if (!request.equals(
                    requests.get(request.idempotencyKey())
                )) {
                    throw new TransactionException(
                        "Idempotency key parameter mismatch"
                    );
                }

                return previous;
            }

            Account source = repository.find(request.sourceId());
            Account destination =
                repository.find(request.destinationId());

            String transactionId =
                "TX-" + sequence.incrementAndGet()
                + "-" + UUID.randomUUID();

            long start = System.nanoTime();

            TransactionResult result = null;

            for (int attempt = 0; attempt <= maxRetries; attempt++) {
                result = executeAttempt(
                    request,
                    source,
                    destination,
                    transactionId,
                    attempt,
                    start
                );

                if (
                    result.status() != Status.FAILED ||
                    attempt == maxRetries
                ) {
                    break;
                }

                try {
                    Thread.sleep(
                        Math.min(2L << attempt, 50L)
                    );
                } catch (InterruptedException exception) {
                    Thread.currentThread().interrupt();

                    result = failure(
                        request,
                        transactionId,
                        attempt,
                        start,
                        "Execution interrupted"
                    );
                    break;
                }
            }

            // ConcurrentHashMap provides atomic key publication.
            TransactionResult existing = idempotency.putIfAbsent(
                request.idempotencyKey(),
                result
            );

            if (existing != null) {
                return existing;
            }

            requests.put(request.idempotencyKey(), request);
            history.add(result);

            return result;
        }

        private TransactionResult executeAttempt(
            TransactionRequest request,
            Account source,
            Account destination,
            String transactionId,
            int attempt,
            long start
        ) {
            Account first =
                Comparator.comparing(Account::id)
                    .compare(source, destination) <= 0
                    ? source : destination;

            Account second = first == source
                ? destination : source;

            first.lock.lock();
            second.lock.lock();

            try {
                long sourceVersion = source.version;
                long destinationVersion = destination.version;

                if (source.balance < request.amountMinorUnits()) {
                    throw new InsufficientFundsException(
                        "Insufficient funds in " + source.id
                    );
                }

                long newDestination = Math.addExact(
                    destination.balance,
                    request.amountMinorUnits()
                );

                long newSource = Math.subtractExact(
                    source.balance,
                    request.amountMinorUnits()
                );

                if (
                    source.version != sourceVersion ||
                    destination.version != destinationVersion
                ) {
                    throw new TransactionException(
                        "Concurrent modification"
                    );
                }

                // Both accounts remain locked during both updates.
                source.balance = newSource;
                destination.balance = newDestination;

                source.version++;
                destination.version++;

                return new TransactionResult(
                    transactionId,
                    source.id,
                    destination.id,
                    request.amountMinorUnits(),
                    Status.COMMITTED,
                    attempt,
                    System.nanoTime() - start,
                    null
                );

            } catch (InsufficientFundsException exception) {
                return new TransactionResult(
                    transactionId,
                    source.id,
                    destination.id,
                    request.amountMinorUnits(),
                    Status.ROLLED_BACK,
                    attempt,
                    System.nanoTime() - start,
                    exception.getMessage()
                );

            } catch (ArithmeticException exception) {
                return new TransactionResult(
                    transactionId,
                    source.id,
                    destination.id,
                    request.amountMinorUnits(),
                    Status.ROLLED_BACK,
                    attempt,
                    System.nanoTime() - start,
                    "Arithmetic overflow"
                );

            } catch (TransactionException exception) {
                return failure(
                    request,
                    transactionId,
                    attempt,
                    start,
                    exception.getMessage()
                );

            } finally {
                second.lock.unlock();
                first.lock.unlock();
            }
        }

        private TransactionResult failure(
            TransactionRequest request,
            String transactionId,
            int attempt,
            long start,
            String error
        ) {
            return new TransactionResult(
                transactionId,
                request.sourceId(),
                request.destinationId(),
                request.amountMinorUnits(),
                Status.FAILED,
                attempt,
                System.nanoTime() - start,
                error
            );
        }

        Map<String, Long> snapshot() {
            List<Account> ordered = repository.all();

            ordered.sort(Comparator.comparing(Account::id));

            for (Account account : ordered) {
                account.lock.lock();
            }

            try {
                Map<String, Long> result = new HashMap<>();

                for (Account account : ordered) {
                    result.put(account.id, account.balance);
                }

                return Map.copyOf(result);

            } finally {
                for (int i = ordered.size() - 1; i >= 0; i--) {
                    ordered.get(i).lock.unlock();
                }
            }
        }

        void verifyInvariant(long expectedTotal) {
            long actual = 0;

            for (long balance : snapshot().values()) {
                if (balance < 0) {
                    throw new AssertionError(
                        "Negative balance detected"
                    );
                }

                actual = Math.addExact(actual, balance);
            }

            if (actual != expectedTotal) {
                throw new AssertionError(
                    "Balance invariant violated: " + actual
                );
            }
        }

        List<TransactionResult> history() {
            synchronized (history) {
                return List.copyOf(history);
            }
        }
    }

    static final class WorkloadRunner {
        private final TransactionService service;

        WorkloadRunner(TransactionService service) {
            this.service = service;
        }

        WorkloadMetrics execute(
            int transactionCount,
            int workerCount
        ) throws Exception {

            if (transactionCount <= 0 || workerCount <= 0) {
                throw new IllegalArgumentException(
                    "Invalid workload configuration"
                );
            }

            long initialTotal = service.snapshot()
                .values()
                .stream()
                .mapToLong(Long::longValue)
                .sum();

            ExecutorService executor =
                Executors.newFixedThreadPool(workerCount);

            List<Callable<TransactionResult>> tasks =
                new ArrayList<>();

            for (int i = 0; i < transactionCount; i++) {
                final int index = i;

                tasks.add(() -> {
                    String source = String.format(
                        "ACC-%03d", index % 4 + 1
                    );

                    String destination = String.format(
                        "ACC-%03d", (index + 1) % 4 + 1
                    );

                    long amount =
                        ThreadLocalRandom.current().nextLong(1, 5001);

                    TransactionRequest request =
                        new TransactionRequest(
                            source,
                            destination,
                            amount,
                            "workload-key-" + index
                        );

                    return service.execute(request);
                });
            }

            long start = System.nanoTime();

            try {
                List<Future<TransactionResult>> futures =
                    executor.invokeAll(tasks);

                for (Future<TransactionResult> future : futures) {
                    future.get();
                }

            } finally {
                executor.shutdown();

                if (
                    !executor.awaitTermination(30, TimeUnit.SECONDS)
                ) {
                    executor.shutdownNow();
                }
            }

            long elapsed = System.nanoTime() - start;

            service.verifyInvariant(initialTotal);

            List<TransactionResult> results = service.history();

            EnumMap<Status, Long> counts =
                new EnumMap<>(Status.class);

            for (Status status : Status.values()) {
                counts.put(status, 0L);
            }

            double totalLatency = 0;
            double maximumLatency = 0;

            for (TransactionResult result : results) {
                counts.merge(result.status(), 1L, Long::sum);

                double latency =
                    result.latencyNanos() / 1_000_000.0;

                totalLatency += latency;
                maximumLatency = Math.max(maximumLatency, latency);
            }

            double averageLatency = results.isEmpty()
                ? 0
                : totalLatency / results.size();

            return new WorkloadMetrics(
                transactionCount,
                workerCount,
                elapsed,
                transactionCount / (elapsed / 1_000_000_000.0),
                Map.copyOf(counts),
                averageLatency,
                maximumLatency
            );
        }
    }

    public static void main(String[] args) throws Exception {
        AccountRepository repository = new AccountRepository();

        for (int i = 1; i <= 4; i++) {
            repository.add(
                new Account(
                    String.format("ACC-%03d", i),
                    1_000_000
                )
            );
        }

        TransactionService service =
            new TransactionService(repository, 3);

        long initialTotal = 4_000_000;

        TransactionRequest successful =
            new TransactionRequest(
                "ACC-001",
                "ACC-002",
                10000,
                "initial-transfer-001"
            );

        TransactionResult first = service.execute(successful);
        TransactionResult repeated = service.execute(successful);

        if (first.status() != Status.COMMITTED) {
            throw new AssertionError("Transfer failed");
        }

        if (!first.transactionId().equals(repeated.transactionId())) {
            throw new AssertionError("Idempotency failure");
        }

        Map<String, Long> before = service.snapshot();

        TransactionResult rejected = service.execute(
            new TransactionRequest(
                "ACC-001",
                "ACC-002",
                999999999,
                "insufficient-funds-001"
            )
        );

        if (rejected.status() != Status.ROLLED_BACK) {
            throw new AssertionError("Insufficient funds test failed");
        }

        if (!before.equals(service.snapshot())) {
            throw new AssertionError("Rollback test failed");
        }

        WorkloadRunner runner = new WorkloadRunner(service);

        WorkloadMetrics metrics = runner.execute(5000, 12);

        service.verifyInvariant(initialTotal);

        System.out.println("\nENTERPRISE TRANSACTION REPORT");
        System.out.println("Transactions: " + metrics.submitted());
        System.out.println("Workers: " + metrics.workers());
        System.out.printf(
            "Throughput: %.2f transactions/second%n",
            metrics.throughput()
        );

        System.out.println("Status counts: " + metrics.statusCounts());

        System.out.printf(
            "Average latency: %.3f ms%n",
            metrics.averageLatencyMs()
        );

        System.out.printf(
            "Maximum latency: %.3f ms%n",
            metrics.maximumLatencyMs()
        );

        System.out.println("\nACCOUNT BALANCES");
        service.snapshot().forEach(
            (id, balance) ->
                System.out.println(id + ": " + balance)
        );

        System.out.println("\nALL TESTS PASSED");
    }
}
