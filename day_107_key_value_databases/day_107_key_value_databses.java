import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;

/**
 * Key-Value Database: Architecture and Access Patterns
 *
 * Java 17 implementation supporting:
 * SET, GET, DELETE, EXISTS, SET_IF_ABSENT,
 * COMPARE_AND_SET, TTL, prefix queries and pagination.
 */
public class KeyValueDatabase {

    private static final int MAX_KEY_LENGTH = 512;
    private static final int MAX_VALUE_BYTES = 1_048_576;

    private static final class Entry {
        private final String value;
        private final long expiresAt;

        Entry(String value, long expiresAt) {
            this.value = value;
            this.expiresAt = expiresAt;
        }
    }

    private final ConcurrentHashMap<String, Entry> data =
            new ConcurrentHashMap<>();

    private final int maxEntries;

    public KeyValueDatabase(int maxEntries) {
        if (maxEntries <= 0) {
            throw new IllegalArgumentException(
                    "Capacity must be positive"
            );
        }

        this.maxEntries = maxEntries;
    }

    public KeyValueDatabase() {
        this(100_000);
    }

    private static void validateKey(String key) {
        if (key == null || key.isEmpty()
                || key.length() > MAX_KEY_LENGTH
                || key.indexOf('\0') >= 0) {
            throw new IllegalArgumentException("Invalid key");
        }
    }

    private static void validateValue(String value) {
        if (value == null) {
            throw new IllegalArgumentException("Value cannot be null");
        }

        if (value.getBytes(StandardCharsets.UTF_8).length
                > MAX_VALUE_BYTES) {
            throw new IllegalArgumentException("Value exceeds 1 MB");
        }
    }

    private static long calculateExpiration(Long ttlMillis) {
        if (ttlMillis == null) {
            return 0L;
        }

        if (ttlMillis <= 0) {
            throw new IllegalArgumentException("TTL must be positive");
        }

        long now = System.nanoTime();
        long duration = TimeUnit.MILLISECONDS.toNanos(ttlMillis);

        if (duration > Long.MAX_VALUE - now) {
            throw new IllegalArgumentException("TTL is too large");
        }

        return now + duration;
    }

    private Entry getLiveEntry(String key) {
        Entry entry = data.get(key);

        if (entry == null) {
            return null;
        }

        if (entry.expiresAt != 0L
                && System.nanoTime() - entry.expiresAt >= 0L) {
            data.remove(key, entry);
            return null;
        }

        return entry;
    }

    public synchronized void set(
            String key,
            String value,
            Long ttlMillis
    ) {
        validateKey(key);
        validateValue(value);

        long expiresAt = calculateExpiration(ttlMillis);

        Entry existing = getLiveEntry(key);

        if (existing == null && data.size() >= maxEntries) {
            throw new IllegalStateException("Database capacity reached");
        }

        data.put(key, new Entry(value, expiresAt));
    }

    public void set(String key, String value) {
        set(key, value, null);
    }

    public Optional<String> get(String key) {
        validateKey(key);

        Entry entry = getLiveEntry(key);

        return entry == null
                ? Optional.empty()
                : Optional.of(entry.value);
    }

    public boolean delete(String key) {
        validateKey(key);

        getLiveEntry(key);
        return data.remove(key) != null;
    }

    public boolean exists(String key) {
        validateKey(key);
        return getLiveEntry(key) != null;
    }

    public synchronized boolean setIfAbsent(
            String key,
            String value,
            Long ttlMillis
    ) {
        validateKey(key);
        validateValue(value);

        long expiresAt = calculateExpiration(ttlMillis);

        if (getLiveEntry(key) != null) {
            return false;
        }

        if (data.size() >= maxEntries) {
            throw new IllegalStateException("Database capacity reached");
        }

        data.put(key, new Entry(value, expiresAt));
        return true;
    }

    public boolean setIfAbsent(String key, String value) {
        return setIfAbsent(key, value, null);
    }

    public boolean compareAndSet(
            String key,
            String expected,
            String replacement
    ) {
        validateKey(key);
        validateValue(expected);
        validateValue(replacement);

        final boolean[] updated = {false};

        data.computeIfPresent(key, (ignored, entry) -> {
            if (entry.expiresAt != 0L
                    && System.nanoTime() - entry.expiresAt >= 0L) {
                return null;
            }

            if (entry.value.equals(expected)) {
                updated[0] = true;
                return new Entry(replacement, entry.expiresAt);
            }

            return entry;
        });

        return updated[0];
    }

    public List<Map.Entry<String, String>> getByPrefix(
            String prefix,
            int limit,
            int offset
    ) {
        if (prefix == null) {
            throw new IllegalArgumentException("Prefix cannot be null");
        }

        if (limit < 0 || offset < 0) {
            throw new IllegalArgumentException(
                    "Limit and offset cannot be negative"
            );
        }

        List<Map.Entry<String, String>> result = new ArrayList<>();

        for (String key : data.keySet()) {
            Entry entry = getLiveEntry(key);

            if (entry != null && key.startsWith(prefix)) {
                result.add(Map.entry(key, entry.value));
            }
        }

        result.sort(Map.Entry.comparingByKey());

        if (offset >= result.size()) {
            return List.of();
        }

        int end = (int) Math.min(
                result.size(),
                (long) offset + limit
        );

        return List.copyOf(result.subList(offset, end));
    }

    public synchronized int count() {
        cleanupExpired();
        return data.size();
    }

    private void cleanupExpired() {
        long now = System.nanoTime();

        data.entrySet().removeIf(entry ->
                entry.getValue().expiresAt != 0L
                && now - entry.getValue().expiresAt >= 0L
        );
    }

    public void clear() {
        data.clear();
    }

    private static void runTests() throws InterruptedException {
        KeyValueDatabase db = new KeyValueDatabase(1000);

        db.set("user:101", "Alice");
        db.set("user:102", "Bob");

        assert db.get("user:101").orElseThrow().equals("Alice");
        assert db.get("missing").isEmpty();
        assert db.exists("user:102");

        assert !db.setIfAbsent("user:101", "Charlie");
        assert db.setIfAbsent("user:103", "Charlie");

        assert db.compareAndSet(
                "user:101",
                "Alice",
                "Updated Alice"
        );

        assert !db.compareAndSet(
                "user:101",
                "Alice",
                "Another Value"
        );

        db.set("session:101", "active", 100L);

        assert db.exists("session:101");

        Thread.sleep(150);

        assert !db.exists("session:101");

        assert db.getByPrefix("user:", 10, 0).size() == 3;

        assert db.delete("user:102");
        assert !db.exists("user:102");

        System.out.println("All tests passed.");
        System.out.println("Remaining entries: " + db.count());
    }

    public static void main(String[] args) {
        try {
            runTests();

            KeyValueDatabase database = new KeyValueDatabase();

            database.set("product:1", "Laptop");
            database.set("product:2", "Keyboard");
            database.set("config:theme", "dark");

            System.out.println("\nKey-value database demonstration");

            System.out.println(
                    "GET product:1: "
                    + database.get("product:1").orElse("NOT FOUND")
            );

            System.out.println(
                    "EXISTS product:2: "
                    + database.exists("product:2")
            );

            System.out.println(
                    "PREFIX product: "
                    + database.getByPrefix("product:", 100, 0)
            );

            System.out.println(
                    "TOTAL ENTRIES: " + database.count()
            );

        } catch (Exception error) {
            System.err.println(
                    "Database execution failed: " + error.getMessage()
            );

            System.exit(1);
        }
    }
}
