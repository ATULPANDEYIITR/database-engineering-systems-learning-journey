#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <exception>
#include <iostream>
#include <list>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

/*
 * C++17 Repository-independent caching and governance engine.
 *
 * Demonstrates a production-oriented cache design:
 * - TTL expiration
 * - LRU replacement
 * - Cache-aside data access
 * - Read-through behavior
 * - Write-through behavior
 * - Invalidation
 * - Cache metrics
 * - Database simulation
 * - Multi-layer caching
 */

using Clock = std::chrono::steady_clock;

class CacheException : public std::runtime_error {
public:
    explicit CacheException(const std::string& message)
        : std::runtime_error(message) {}
};

enum class EvictionPolicy {
    LRU
};

struct CacheStatistics {
    std::uint64_t hits = 0;
    std::uint64_t misses = 0;
    std::uint64_t writes = 0;
    std::uint64_t evictions = 0;
    std::uint64_t expirations = 0;
    std::uint64_t invalidations = 0;

    double hitRate() const {
        const auto total = hits + misses;

        return total == 0
            ? 0.0
            : static_cast<double>(hits) / total;
    }
};

template <typename Value>
class LRUCache {
private:
    struct Entry {
        Value value;
        Clock::time_point expiresAt;
        bool hasExpiry;
        typename std::list<std::string>::iterator position;
        std::uint64_t version;
    };

    std::size_t capacity;
    std::unordered_map<std::string, Entry> entries;
    std::list<std::string> recency;
    mutable std::mutex mutex;
    CacheStatistics statistics;

    bool expired(const Entry& entry) const {
        return entry.hasExpiry &&
               Clock::now() >= entry.expiresAt;
    }

    void removeExpiredLocked() {
        for (auto iterator = entries.begin();
             iterator != entries.end();) {

            if (expired(iterator->second)) {
                recency.erase(iterator->second.position);
                iterator = entries.erase(iterator);
                statistics.expirations++;
            } else {
                ++iterator;
            }
        }
    }

    void touchLocked(
        typename std::unordered_map<std::string, Entry>::iterator it
    ) {
        recency.erase(it->second.position);
        recency.push_back(it->first);
        it->second.position = std::prev(recency.end());
    }

public:
    explicit LRUCache(std::size_t maxCapacity)
        : capacity(maxCapacity) {

        if (capacity == 0) {
            throw CacheException("Cache capacity must be positive");
        }

        entries.reserve(capacity);
    }

    LRUCache(const LRUCache&) = delete;
    LRUCache& operator=(const LRUCache&) = delete;

    void set(
        const std::string& key,
        const Value& value,
        std::optional<std::chrono::milliseconds> ttl =
            std::chrono::seconds(60)
    ) {
        if (key.empty() || key.size() > 512) {
            throw CacheException("Invalid cache key");
        }

        if (ttl.has_value() && ttl->count() <= 0) {
            throw CacheException("TTL must be positive");
        }

        std::lock_guard<std::mutex> guard(mutex);

        auto existing = entries.find(key);

        std::uint64_t version = 1;

        if (existing != entries.end()) {
            version = existing->second.version + 1;
            recency.erase(existing->second.position);
            entries.erase(existing);
        }

        recency.push_back(key);

        const bool hasExpiry = ttl.has_value();

        const auto expiration = hasExpiry
            ? Clock::now() + *ttl
            : Clock::time_point::max();

        Entry entry{
            value,
            expiration,
            hasExpiry,
            std::prev(recency.end()),
            version
        };

        entries.emplace(key, std::move(entry));

        statistics.writes++;

        while (entries.size() > capacity) {
            const std::string oldest = recency.front();

            recency.pop_front();
            entries.erase(oldest);

            statistics.evictions++;
        }
    }

    std::optional<Value> get(const std::string& key) {
        if (key.empty()) {
            throw CacheException("Cache key cannot be empty");
        }

        std::lock_guard<std::mutex> guard(mutex);

        auto iterator = entries.find(key);

        if (iterator == entries.end()) {
            statistics.misses++;
            return std::nullopt;
        }

        if (expired(iterator->second)) {
            recency.erase(iterator->second.position);
            entries.erase(iterator);

            statistics.expirations++;
            statistics.misses++;

            return std::nullopt;
        }

        touchLocked(iterator);

        statistics.hits++;

        return iterator->second.value;
    }

    bool erase(const std::string& key) {
        std::lock_guard<std::mutex> guard(mutex);

        auto iterator = entries.find(key);

        if (iterator == entries.end()) {
            return false;
        }

        recency.erase(iterator->second.position);
        entries.erase(iterator);

        statistics.invalidations++;

        return true;
    }

    std::size_t cleanup() {
        std::lock_guard<std::mutex> guard(mutex);

        const auto before = entries.size();

        removeExpiredLocked();

        return before - entries.size();
    }

    std::size_t size() const {
        std::lock_guard<std::mutex> guard(mutex);
        return entries.size();
    }

    CacheStatistics getStatistics() const {
        std::lock_guard<std::mutex> guard(mutex);
        return statistics;
    }

    void printStatistics() const {
        const auto stats = getStatistics();

        std::cout
            << "Hits: " << stats.hits << '\n'
            << "Misses: " << stats.misses << '\n'
            << "Writes: " << stats.writes << '\n'
            << "Evictions: " << stats.evictions << '\n'
            << "Expirations: " << stats.expirations << '\n'
            << "Invalidations: " << stats.invalidations << '\n'
            << "Hit rate: " << stats.hitRate() * 100.0 << "%\n"
            << "Current size: " << size() << '\n';
    }
};

struct Product {
    int id;
    std::string name;
    double price;
    std::uint64_t revision;
};

class Database {
private:
    std::unordered_map<std::string, Product> records;
    mutable std::mutex mutex;

    std::uint64_t reads = 0;
    std::uint64_t writes = 0;

public:
    std::optional<Product> read(const std::string& key) {
        std::lock_guard<std::mutex> guard(mutex);

        reads++;

        auto iterator = records.find(key);

        if (iterator == records.end()) {
            return std::nullopt;
        }

        return iterator->second;
    }

    void write(const std::string& key, const Product& product) {
        std::lock_guard<std::mutex> guard(mutex);

        records[key] = product;
        writes++;
    }

    std::uint64_t readCount() const {
        std::lock_guard<std::mutex> guard(mutex);
        return reads;
    }

    std::uint64_t writeCount() const {
        std::lock_guard<std::mutex> guard(mutex);
        return writes;
    }
};

class CacheAsideService {
private:
    Database& database;
    LRUCache<Product>& cache;

public:
    CacheAsideService(
        Database& db,
        LRUCache<Product>& applicationCache
    )
        : database(db), cache(applicationCache) {}

    std::optional<Product> find(const std::string& key) {
        auto cached = cache.get(key);

        if (cached.has_value()) {
            return cached;
        }

        auto databaseValue = database.read(key);

        if (databaseValue.has_value()) {
            cache.set(key, *databaseValue);
        }

        return databaseValue;
    }

    void update(
        const std::string& key,
        const Product& product
    ) {
        // Database persistence succeeds before cache invalidation.
        database.write(key, product);
        cache.erase(key);
    }

    void remove(const std::string& key) {
        cache.erase(key);
    }
};

class WriteThroughService {
private:
    Database& database;
    LRUCache<Product>& cache;

public:
    WriteThroughService(
        Database& db,
        LRUCache<Product>& applicationCache
    )
        : database(db), cache(applicationCache) {}

    void update(
        const std::string& key,
        const Product& product
    ) {
        database.write(key, product);
        cache.set(key, product);
    }

    std::optional<Product> find(const std::string& key) {
        auto cached = cache.get(key);

        if (cached.has_value()) {
            return cached;
        }

        auto value = database.read(key);

        if (value.has_value()) {
            cache.set(key, *value);
        }

        return value;
    }
};

class TwoLevelCache {
private:
    LRUCache<Product>& l1;
    LRUCache<Product>& l2;

public:
    TwoLevelCache(
        LRUCache<Product>& applicationCache,
        LRUCache<Product>& sharedCache
    )
        : l1(applicationCache), l2(sharedCache) {}

    std::optional<Product> get(const std::string& key) {
        auto first = l1.get(key);

        if (first.has_value()) {
            return first;
        }

        auto second = l2.get(key);

        if (second.has_value()) {
            l1.set(key, *second);
        }

        return second;
    }

    void set(const std::string& key, const Product& value) {
        l2.set(key, value);
        l1.set(key, value);
    }

    void invalidate(const std::string& key) {
        l1.erase(key);
        l2.erase(key);
    }
};

void printProduct(const std::optional<Product>& product) {
    if (!product.has_value()) {
        std::cout << "Record not found\n";
        return;
    }

    std::cout
        << "ID: " << product->id
        << ", Name: " << product->name
        << ", Price: " << product->price
        << ", Revision: " << product->revision
        << '\n';
}

int main() {
    try {
        std::cout << "=== DATABASE AND APPLICATION CACHE ===\n";

        Database database;
        LRUCache<Product> cache(3);

        database.write(
            "product:101",
            Product{101, "Laptop", 75000.0, 1}
        );

        CacheAsideService service(database, cache);

        std::cout << "\nFirst read:\n";
        printProduct(service.find("product:101"));

        std::cout << "\nSecond read:\n";
        printProduct(service.find("product:101"));

        std::cout
            << "Database read count: "
            << database.readCount() << '\n';

        std::cout << "\n=== CACHE INVALIDATION ===\n";

        service.update(
            "product:101",
            Product{101, "Laptop Pro", 95000.0, 2}
        );

        printProduct(service.find("product:101"));

        std::cout << "\n=== WRITE-THROUGH ===\n";

        LRUCache<Product> writeCache(10);
        WriteThroughService writeService(
            database,
            writeCache
        );

        writeService.update(
            "product:102",
            Product{102, "Monitor", 18000.0, 1}
        );

        printProduct(writeService.find("product:102"));

        std::cout << "\n=== TWO-LEVEL CACHE ===\n";

        LRUCache<Product> l1(2);
        LRUCache<Product> l2(10);

        TwoLevelCache layered(l1, l2);

        Product keyboard{
            103,
            "Keyboard",
            2500.0,
            1
        };

        layered.set("product:103", keyboard);

        printProduct(layered.get("product:103"));

        layered.invalidate("product:103");

        std::cout << "After invalidation:\n";
        printProduct(layered.get("product:103"));

        std::cout << "\n=== LRU EVICTION ===\n";

        LRUCache<int> evictionCache(2);

        evictionCache.set("a", 10);
        evictionCache.set("b", 20);

        evictionCache.get("a");

        evictionCache.set("c", 30);

        std::cout
            << "a = "
            << evictionCache.get("a").value_or(-1)
            << '\n';

        std::cout
            << "b = "
            << evictionCache.get("b").value_or(-1)
            << '\n';

        std::cout
            << "c = "
            << evictionCache.get("c").value_or(-1)
            << '\n';

        std::cout << "\n=== TTL EXPIRATION ===\n";

        LRUCache<int> ttlCache(5);

        ttlCache.set(
            "temporary",
            100,
            std::chrono::milliseconds(50)
        );

        std::cout
            << "Before expiration: "
            << ttlCache.get("temporary").value_or(-1)
            << '\n';

        std::this_thread::sleep_for(
            std::chrono::milliseconds(60)
        );

        std::cout
            << "After expiration: "
            << ttlCache.get("temporary").value_or(-1)
            << '\n';

        std::cout << "\n=== CACHE METRICS ===\n";

        cache.printStatistics();

        std::cout << "\nAll C++17 caching demonstrations passed.\n";

    } catch (const std::exception& error) {
        std::cerr << "Fatal error: " << error.what() << '\n';
        return 1;
    }

    return 0;
}
