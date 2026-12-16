#include <algorithm>
#include <cassert>
#include <chrono>
#include <cstddef>
#include <iostream>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

/*
 * Key-Value Database: Architecture and Access Patterns
 *
 * C++17 implementation supporting:
 * SET, GET, DELETE, EXISTS, SET_IF_ABSENT,
 * COMPARE_AND_SET, TTL, prefix retrieval and pagination.
 */

class KeyValueDatabase {
private:
    using Clock = std::chrono::steady_clock;

    struct Entry {
        std::string value;
        std::optional<Clock::time_point> expiresAt;
    };

    std::unordered_map<std::string, Entry> data;
    std::size_t maxEntries;
    mutable std::mutex mutex;

    static void validateKey(const std::string& key) {
        if (key.empty() || key.size() > 512) {
            throw std::invalid_argument("Invalid key length");
        }

        if (key.find('\0') != std::string::npos) {
            throw std::invalid_argument("Null characters are not allowed");
        }
    }

    static void validateValue(const std::string& value) {
        if (value.size() > 1048576) {
            throw std::invalid_argument("Value exceeds 1 MB");
        }
    }

    static std::optional<Clock::time_point> expiration(
        std::optional<std::chrono::milliseconds> ttl
    ) {
        if (!ttl.has_value()) {
            return std::nullopt;
        }

        if (ttl->count() <= 0) {
            throw std::invalid_argument("TTL must be positive");
        }

        return Clock::now() + *ttl;
    }

    bool removeExpired(const std::string& key) {
        auto it = data.find(key);

        if (it == data.end()) {
            return false;
        }

        if (
            it->second.expiresAt.has_value() &&
            Clock::now() >= *it->second.expiresAt
        ) {
            data.erase(it);
            return true;
        }

        return false;
    }

    void cleanupExpired() {
        const auto now = Clock::now();

        for (auto it = data.begin(); it != data.end();) {
            if (
                it->second.expiresAt.has_value() &&
                now >= *it->second.expiresAt
            ) {
                it = data.erase(it);
            } else {
                ++it;
            }
        }
    }

public:
    explicit KeyValueDatabase(std::size_t capacity = 100000)
        : maxEntries(capacity) {
        if (capacity == 0) {
            throw std::invalid_argument("Capacity must be positive");
        }

        data.reserve(capacity);
    }

    void set(
        const std::string& key,
        const std::string& value,
        std::optional<std::chrono::milliseconds> ttl = std::nullopt
    ) {
        validateKey(key);
        validateValue(value);

        auto expiresAt = expiration(ttl);

        std::lock_guard<std::mutex> lock(mutex);

        removeExpired(key);

        if (data.find(key) == data.end() && data.size() >= maxEntries) {
            throw std::overflow_error("Database capacity reached");
        }

        data[key] = Entry{value, expiresAt};
    }

    std::optional<std::string> get(const std::string& key) {
        validateKey(key);

        std::lock_guard<std::mutex> lock(mutex);

        auto it = data.find(key);

        if (it == data.end()) {
            return std::nullopt;
        }

        if (removeExpired(key)) {
            return std::nullopt;
        }

        return data.at(key).value;
    }

    bool erase(const std::string& key) {
        validateKey(key);

        std::lock_guard<std::mutex> lock(mutex);

        removeExpired(key);
        return data.erase(key) > 0;
    }

    bool exists(const std::string& key) {
        validateKey(key);

        std::lock_guard<std::mutex> lock(mutex);

        if (removeExpired(key)) {
            return false;
        }

        return data.find(key) != data.end();
    }

    bool setIfAbsent(
        const std::string& key,
        const std::string& value,
        std::optional<std::chrono::milliseconds> ttl = std::nullopt
    ) {
        validateKey(key);
        validateValue(value);

        auto expiresAt = expiration(ttl);

        std::lock_guard<std::mutex> lock(mutex);

        removeExpired(key);

        if (data.find(key) != data.end()) {
            return false;
        }

        if (data.size() >= maxEntries) {
            throw std::overflow_error("Database capacity reached");
        }

        data.emplace(key, Entry{value, expiresAt});
        return true;
    }

    bool compareAndSet(
        const std::string& key,
        const std::string& expected,
        const std::string& replacement
    ) {
        validateKey(key);
        validateValue(expected);
        validateValue(replacement);

        std::lock_guard<std::mutex> lock(mutex);

        if (removeExpired(key)) {
            return false;
        }

        auto it = data.find(key);

        if (it == data.end() || it->second.value != expected) {
            return false;
        }

        it->second.value = replacement;
        return true;
    }

    std::vector<std::pair<std::string, std::string>> getByPrefix(
        const std::string& prefix,
        std::size_t limit = 100,
        std::size_t offset = 0
    ) {
        std::lock_guard<std::mutex> lock(mutex);

        cleanupExpired();

        std::vector<std::pair<std::string, std::string>> result;

        for (const auto& [key, entry] : data) {
            if (key.compare(0, prefix.size(), prefix) == 0) {
                result.emplace_back(key, entry.value);
            }
        }

        std::sort(
            result.begin(),
            result.end(),
            [](const auto& a, const auto& b) {
                return a.first < b.first;
            }
        );

        if (offset >= result.size()) {
            return {};
        }

        auto start = result.begin() + static_cast<std::ptrdiff_t>(offset);
        auto end = result.begin() + static_cast<std::ptrdiff_t>(
            std::min(result.size(), offset + limit)
        );

        return {start, end};
    }

    std::size_t count() {
        std::lock_guard<std::mutex> lock(mutex);

        cleanupExpired();
        return data.size();
    }

    void clear() {
        std::lock_guard<std::mutex> lock(mutex);
        data.clear();
    }
};

int main() {
    try {
        KeyValueDatabase db(1000);

        db.set("user:101", "Alice");
        db.set("user:102", "Bob");

        assert(db.get("user:101").value() == "Alice");
        assert(!db.get("missing").has_value());
        assert(db.exists("user:102"));

        assert(!db.setIfAbsent("user:101", "Charlie"));
        assert(db.setIfAbsent("user:103", "Charlie"));

        assert(
            db.compareAndSet("user:101", "Alice", "Updated Alice")
        );

        assert(
            !db.compareAndSet("user:101", "Alice", "Another Value")
        );

        db.set(
            "session:101",
            "active",
            std::chrono::milliseconds(100)
        );

        assert(db.exists("session:101"));

        std::this_thread::sleep_for(std::chrono::milliseconds(150));

        assert(!db.exists("session:101"));

        auto users = db.getByPrefix("user:");

        assert(users.size() == 3);
        assert(db.erase("user:102"));
        assert(!db.exists("user:102"));

        std::cout << "All tests passed.\n";
        std::cout << "Remaining entries: " << db.count() << "\n";

        KeyValueDatabase demo;

        demo.set("product:1", "Laptop");
        demo.set("product:2", "Keyboard");
        demo.set("config:theme", "dark");

        std::cout << "\nKey-value database demonstration\n";
        std::cout << "GET product:1: "
                  << demo.get("product:1").value_or("NOT FOUND")
                  << "\n";

        std::cout << "EXISTS product:2: "
                  << std::boolalpha << demo.exists("product:2")
                  << "\n";

        std::cout << "PREFIX product:\n";

        for (const auto& [key, value] : demo.getByPrefix("product:")) {
            std::cout << key << " = " << value << "\n";
        }

        std::cout << "TOTAL ENTRIES: " << demo.count() << "\n";

    } catch (const std::exception& error) {
        std::cerr << "Database error: " << error.what() << "\n";
        return 1;
    }

    return 0;
}
