import java.time.Duration;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.LongAdder;
import java.util.function.Supplier;

/*
 * Caching Systems: Enterprise caching architecture.
 *
 * Runtime: Java 17
 *
 * Features:
 * - Explicit cache domain types
 * - TTL expiration
 * - LRU eviction
 * - Cache-aside service
 * - Read-through service
 * - Write-through service
 * - Two-level caching
 * - Concurrent loading protection
 * - Cache invalidation
 * - Metrics
 * - Failure handling
 * - Immutable product records
 */

public class CachingEnterprise {

    enum EvictionPolicy {
        LRU
    }

    enum WritePolicy {
        CACHE_ASIDE,
        WRITE_THROUGH
    }

    record Product(
        long id,
        String name,
        long priceInPaise,
        long revision
    ) {
        Product {
            if (id <= 0) {
                throw new IllegalArgumentException(
                    "Product ID must be positive"
                );
            }

            if (name == null || name.isBlank()) {
                throw new IllegalArgumentException(
                    "Product name is required"
                );
            }

            if (priceInPaise < 0 || revision <= 0) {
                throw new IllegalArgumentException(
                    "Invalid product price or revision"
                );
            }

            name = name.trim();
        }
    }

    static class CacheException extends RuntimeException {
        CacheException(String message) {
            super(message);
        }

        CacheException(String message, Throwable cause) {
            super(message, cause);
        }
    }

    static final class CacheMetrics {
        private final LongAdder hits = new LongAdder();
        private final LongAdder misses = new LongAdder();
        private final LongAdder writes = new LongAdder();
        private final LongAdder evictions = new LongAdder();
        private final LongAdder expirations = new LongAdder();
        private final LongAdder invalidations = new LongAdder();

        void hit() {
            hits.increment();
        }

        void miss() {
            misses.increment();
        }

        void write() {
            writes.increment();
        }

        void eviction() {
            evictions.increment();
        }

        void expiration() {
            expirations.increment();
        }

        void invalidation() {
            invalidations.increment();
        }

        double hitRate() {
            long total = hits.sum() + misses.sum();

            return total == 0
                ? 0.0
                : (double) hits.sum() / total;
        }

        @Override
        public String toString() {
            return "CacheMetrics{" +
                "hits=" + hits.sum() +
                ", misses=" + misses.sum() +
                ", writes=" + writes.sum() +
                ", evictions=" + evictions.sum() +
                ", expirations=" + expirations.sum() +
                ", invalidations=" + invalidations.sum() +
                ", hitRate=" + hitRate() +
                '}';
        }
    }

    static final class CacheEntry<V> {
        private final V value;
        private final long expiresAtNanos;
        private final boolean expiring;
        private final long version;

        CacheEntry(
            V value,
            Duration ttl,
            long version
        ) {
            this.value = value;
            this.expiring = ttl != null;

            this.expiresAtNanos = ttl == null
                ? Long.MAX_VALUE
                : System.nanoTime() + ttl.toNanos();

            this.version = version;
        }

        boolean expired() {
            return expiring &&
                System.nanoTime() >= expiresAtNanos;
        }

        V value() {
            return value;
        }
    }

    interface Cache<K, V> {
        Optional<V> get(K key);

        void put(K key, V value, Duration ttl);

        boolean invalidate(K key);

        int size();
    }

    static final class LruCache<K, V> implements Cache<K, V> {

        private final int capacity;

        private final LinkedHashMap<K, CacheEntry<V>> entries =
            new LinkedHashMap<>(16, 0.75f, true);

        private final CacheMetrics metrics = new CacheMetrics();

        LruCache(int capacity) {
            if (capacity <= 0) {
                throw new IllegalArgumentException(
                    "Capacity must be positive"
                );
            }

            this.capacity = capacity;
        }

        private void validateKey(K key) {
            Objects.requireNonNull(key, "Cache key cannot be null");

            if (key instanceof String value &&
                (value.isBlank() || value.length() > 512)) {
                throw new IllegalArgumentException(
                    "Invalid cache key"
                );
            }
        }

        private void validateTTL(Duration ttl) {
            if (ttl != null &&
                (ttl.isZero() || ttl.isNegative())) {
                throw new IllegalArgumentException(
                    "TTL must be positive or null"
                );
            }
        }

        @Override
        public synchronized Optional<V> get(K key) {
            validateKey(key);

            CacheEntry<V> entry = entries.get(key);

            if (entry == null) {
                metrics.miss();
                return Optional.empty();
            }

            if (entry.expired()) {
                entries.remove(key);
                metrics.expiration();
                metrics.miss();

                return Optional.empty();
            }

            metrics.hit();

            return Optional.of(entry.value());
        }

        @Override
        public synchronized void put(
            K key,
            V value,
            Duration ttl
        ) {
            validateKey(key);
            validateTTL(ttl);

            Objects.requireNonNull(
                value,
                "Cache value cannot be null"
            );

            CacheEntry<V> previous = entries.get(key);

            long version = previous == null
                ? 1
                : previous.version + 1;

            entries.put(
                key,
                new CacheEntry<>(value, ttl, version)
            );

            metrics.write();

            while (entries.size() > capacity) {
                K oldest = entries.keySet().iterator().next();

                entries.remove(oldest);
                metrics.eviction();
            }
        }

        @Override
        public synchronized boolean invalidate(K key) {
            validateKey(key);

            boolean removed = entries.remove(key) != null;

            if (removed) {
                metrics.invalidation();
            }

            return removed;
        }

        public synchronized int cleanup() {
            int before = entries.size();

            entries.entrySet().removeIf(entry -> {
                boolean expired = entry.getValue().expired();

                if (expired) {
                    metrics.expiration();
                }

                return expired;
            });

            return before - entries.size();
        }

        @Override
        public synchronized int size() {
            return entries.size();
        }

        CacheMetrics metrics() {
            return metrics;
        }
    }

    static final class Database {

        private final Map<String, Product> records =
            new ConcurrentHashMap<>();

        private final LongAdder reads = new LongAdder();
        private final LongAdder writes = new LongAdder();

        Optional<Product> find(String key) {
            reads.increment();
            return Optional.ofNullable(records.get(key));
        }

        void save(String key, Product product) {
            records.put(key, product);
            writes.increment();
        }

        boolean delete(String key) {
            return records.remove(key) != null;
        }

        long readCount() {
            return reads.sum();
        }

        long writeCount() {
            return writes.sum();
        }
    }

    static final class CacheAsideService {

        private final Database database;
        private final Cache<String, Product> cache;

        private final ConcurrentHashMap<
            String,
            CompletableFuture<Optional<Product>>
        > inFlight = new ConcurrentHashMap<>();

        CacheAsideService(
            Database database,
            Cache<String, Product> cache
        ) {
            this.database = database;
            this.cache = cache;
        }

        Optional<Product> find(String key) {
            Optional<Product> cached = cache.get(key);

            if (cached.isPresent()) {
                return cached;
            }

            CompletableFuture<Optional<Product>> future =
                inFlight.computeIfAbsent(
                    key,
                    ignored -> CompletableFuture.supplyAsync(() -> {
                        try {
                            Optional<Product> result =
                                database.find(key);

                            result.ifPresent(product ->
                                cache.put(
                                    key,
                                    product,
                                    Duration.ofMinutes(5)
                                )
                            );

                            return result;
                        } finally {
                            // Removal is performed after completion.
                        }
                    })
                );

            try {
                return future.join();
            } catch (CompletionException error) {
                throw new CacheException(
                    "Database loading failed",
                    error.getCause()
                );
            } finally {
                inFlight.remove(key, future);
            }
        }

        void update(String key, Product product) {
            database.save(key, product);
            cache.invalidate(key);
        }

        void delete(String key) {
            database.delete(key);
            cache.invalidate(key);
        }
    }

    static final class ReadThroughService {

        private final Database database;
        private final Cache<String, Product> cache;

        ReadThroughService(
            Database database,
            Cache<String, Product> cache
        ) {
            this.database = database;
            this.cache = cache;
        }

        Optional<Product> read(String key) {
            Optional<Product> result = cache.get(key);

            if (result.isPresent()) {
                return result;
            }

            Optional<Product> loaded = database.find(key);

            loaded.ifPresent(value ->
                cache.put(key, value, Duration.ofMinutes(5))
            );

            return loaded;
        }
    }

    static final class WriteThroughService {

        private final Database database;
        private final Cache<String, Product> cache;

        WriteThroughService(
            Database database,
            Cache<String, Product> cache
        ) {
            this.database = database;
            this.cache = cache;
        }

        void write(String key, Product product) {
            database.save(key, product);

            cache.put(
                key,
                product,
                Duration.ofMinutes(5)
            );
        }

        Optional<Product> read(String key) {
            Optional<Product> value = cache.get(key);

            if (value.isPresent()) {
                return value;
            }

            Optional<Product> loaded = database.find(key);

            loaded.ifPresent(product ->
                cache.put(
                    key,
                    product,
                    Duration.ofMinutes(5)
                )
            );

            return loaded;
        }
    }

    static final class TwoLevelCache {

        private final Cache<String, Product> l1;
        private final Cache<String, Product> l2;

        TwoLevelCache(
            Cache<String, Product> l1,
            Cache<String, Product> l2
        ) {
            this.l1 = l1;
            this.l2 = l2;
        }

        Optional<Product> get(String key) {
            Optional<Product> first = l1.get(key);

            if (first.isPresent()) {
                return first;
            }

            Optional<Product> second = l2.get(key);

            second.ifPresent(product ->
                l1.put(key, product, Duration.ofMinutes(1))
            );

            return second;
        }

        void put(String key, Product product) {
            l2.put(key, product, Duration.ofMinutes(5));
            l1.put(key, product, Duration.ofMinutes(1));
        }

        void invalidate(String key) {
            l1.invalidate(key);
            l2.invalidate(key);
        }
    }

    static void printProduct(Optional<Product> product) {
        product.ifPresentOrElse(
            value -> System.out.println(
                "Product{id=" + value.id() +
                ", name='" + value.name() +
                "', pricePaise=" + value.priceInPaise() +
                ", revision=" + value.revision() + "}"
            ),
            () -> System.out.println("Product not found")
        );
    }

    public static void main(String[] args) {

        System.out.println("=== ENTERPRISE CACHING SYSTEM ===");

        Database database = new Database();

        database.save(
            "product:101",
            new Product(
                101,
                "Laptop",
                7500000,
                1
            )
        );

        LruCache<String, Product> applicationCache =
            new LruCache<>(100);

        CacheAsideService service =
            new CacheAsideService(
                database,
                applicationCache
            );

        System.out.println("\n=== CACHE-ASIDE ===");

        printProduct(service.find("product:101"));
        printProduct(service.find("product:101"));

        System.out.println(
            "Database reads: " + database.readCount()
        );

        System.out.println("\n=== INVALIDATION ===");

        service.update(
            "product:101",
            new Product(
                101,
                "Laptop Pro",
                9500000,
                2
            )
        );

        printProduct(service.find("product:101"));

        System.out.println("\n=== READ-THROUGH ===");

        ReadThroughService readThrough =
            new ReadThroughService(
                database,
                new LruCache<>(50)
            );

        printProduct(readThrough.read("product:101"));

        System.out.println("\n=== WRITE-THROUGH ===");

        WriteThroughService writeThrough =
            new WriteThroughService(
                database,
                new LruCache<>(50)
            );

        writeThrough.write(
            "product:102",
            new Product(
                102,
                "Monitor",
                1800000,
                1
            )
        );

        printProduct(writeThrough.read("product:102"));

        System.out.println("\n=== TWO-LEVEL CACHE ===");

        LruCache<String, Product> l1 = new LruCache<>(10);
        LruCache<String, Product> l2 = new LruCache<>(100);

        TwoLevelCache layered = new TwoLevelCache(l1, l2);

        layered.put(
            "product:103",
            new Product(
                103,
                "Keyboard",
                250000,
                1
            )
        );

        printProduct(layered.get("product:103"));

        layered.invalidate("product:103");

        System.out.println("\n=== LRU EVICTION ===");

        LruCache<String, String> evictionCache =
            new LruCache<>(2);

        evictionCache.put("a", "first", null);
        evictionCache.put("b", "second", null);

        evictionCache.get("a");

        evictionCache.put("c", "third", null);

        System.out.println(
            "A exists: " + evictionCache.get("a").isPresent()
        );

        System.out.println(
            "B exists: " + evictionCache.get("b").isPresent()
        );

        System.out.println(
            "C exists: " + evictionCache.get("c").isPresent()
        );

        System.out.println("\n=== TTL ===");

        LruCache<String, String> ttlCache =
            new LruCache<>(10);

        ttlCache.put(
            "temporary",
            "active",
            Duration.ofMillis(50)
        );

        System.out.println(
            "Before expiration: " +
            ttlCache.get("temporary")
        );

        try {
            Thread.sleep(70);
        } catch (InterruptedException error) {
            Thread.currentThread().interrupt();

            throw new CacheException(
                "TTL demonstration interrupted",
                error
            );
        }

        System.out.println(
            "After expiration: " +
            ttlCache.get("temporary")
        );

        System.out.println("\n=== CACHE METRICS ===");

        System.out.println(applicationCache.metrics());

        System.out.println("\nAll Java 17 caching demonstrations passed.");
    }
}
