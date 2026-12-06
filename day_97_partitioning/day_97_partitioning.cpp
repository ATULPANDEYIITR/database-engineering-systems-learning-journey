#include <algorithm>
#include <cstdint>
#include <exception>
#include <functional>
#include <iomanip>
#include <iostream>
#include <map>
#include <memory>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

/*
 * C++17 Partitioning and Repository Storage Engine
 *
 * Implements:
 * - Range partitioning
 * - List partitioning
 * - Hash partitioning
 * - Deterministic routing
 * - Partition pruning
 * - Record migration
 * - Duplicate detection
 * - Statistics
 * - Validation and failure handling
 */

enum class PartitionType {
    RANGE,
    LIST,
    HASH
};

struct Record {
    std::uint64_t id;
    long long key;
    std::string payload;
};

struct PartitionStats {
    std::string name;
    std::size_t records;
};

class PartitionException : public std::runtime_error {
public:
    explicit PartitionException(const std::string& message)
        : std::runtime_error(message) {}
};

class Partition {
public:
    std::string name;
    PartitionType type;
    long long lower = 0;
    long long upper = 0;
    std::set<long long> values;
    int modulus = 0;
    int remainder = 0;
    bool isDefault = false;

    static Partition range(
        const std::string& name,
        long long lower,
        long long upper
    ) {
        Partition p;
        p.name = name;
        p.type = PartitionType::RANGE;
        p.lower = lower;
        p.upper = upper;
        return p;
    }

    static Partition list(
        const std::string& name,
        std::set<long long> values
    ) {
        Partition p;
        p.name = name;
        p.type = PartitionType::LIST;
        p.values = std::move(values);
        return p;
    }

    static Partition hash(
        const std::string& name,
        int modulus,
        int remainder
    ) {
        Partition p;
        p.name = name;
        p.type = PartitionType::HASH;
        p.modulus = modulus;
        p.remainder = remainder;
        return p;
    }

    static Partition defaultPartition(
        const std::string& name,
        PartitionType type
    ) {
        Partition p;
        p.name = name;
        p.type = type;
        p.isDefault = true;
        return p;
    }

    bool matches(long long key) const {
        if (isDefault) return false;

        switch (type) {
            case PartitionType::RANGE:
                return key >= lower && key < upper;

            case PartitionType::LIST:
                return values.count(key) > 0;

            case PartitionType::HASH:
                return static_cast<int>(
                    static_cast<unsigned long long>(key) %
                    static_cast<unsigned long long>(modulus)
                ) == remainder;
        }

        return false;
    }
};

class PartitionEngine {
private:
    PartitionType type;

    std::map<std::string, Partition> partitions;

    std::map<std::string, std::map<std::uint64_t, Record>> storage;

    std::unordered_map<std::uint64_t, std::string> recordIndex;

    std::string defaultName;

    bool hasDefault = false;

    void validate(const Partition& candidate) const {
        if (candidate.name.empty()) {
            throw PartitionException("Partition name cannot be empty");
        }

        if (candidate.type != type) {
            throw PartitionException("Partition type mismatch");
        }

        if (partitions.count(candidate.name)) {
            throw PartitionException("Duplicate partition name");
        }

        if (candidate.isDefault) {
            if (hasDefault) {
                throw PartitionException("Default partition already exists");
            }
            return;
        }

        for (const auto& entry : partitions) {
            const Partition& existing = entry.second;

            if (existing.isDefault) continue;

            if (type == PartitionType::RANGE) {
                if (
                    candidate.lower < existing.upper &&
                    existing.lower < candidate.upper
                ) {
                    throw PartitionException("Overlapping ranges");
                }
            }

            if (type == PartitionType::LIST) {
                for (long long value : candidate.values) {
                    if (existing.values.count(value)) {
                        throw PartitionException("Duplicate list value");
                    }
                }
            }

            if (type == PartitionType::HASH) {
                if (candidate.modulus <= 0) {
                    throw PartitionException("Invalid hash modulus");
                }

                if (candidate.modulus != existing.modulus) {
                    throw PartitionException("Hash modulus mismatch");
                }

                if (candidate.remainder == existing.remainder) {
                    throw PartitionException("Duplicate hash remainder");
                }
            }
        }

        if (type == PartitionType::RANGE &&
            candidate.lower >= candidate.upper) {
            throw PartitionException("Invalid range bounds");
        }

        if (type == PartitionType::LIST &&
            candidate.values.empty()) {
            throw PartitionException("List values cannot be empty");
        }

        if (type == PartitionType::HASH) {
            if (
                candidate.modulus <= 0 ||
                candidate.remainder < 0 ||
                candidate.remainder >= candidate.modulus
            ) {
                throw PartitionException("Invalid hash configuration");
            }
        }
    }

public:
    explicit PartitionEngine(PartitionType partitionType)
        : type(partitionType) {}

    void addPartition(const Partition& partition) {
        validate(partition);

        partitions.emplace(partition.name, partition);
        storage.emplace(partition.name, std::map<std::uint64_t, Record>{});

        if (partition.isDefault) {
            hasDefault = true;
            defaultName = partition.name;
        }
    }

    std::string route(long long key) const {
        for (const auto& entry : partitions) {
            if (entry.second.matches(key)) {
                return entry.first;
            }
        }

        if (hasDefault) return defaultName;

        throw PartitionException("No matching partition");
    }

    std::string insert(const Record& record) {
        if (record.id == 0) {
            throw PartitionException("Record ID must be positive");
        }

        if (recordIndex.count(record.id)) {
            throw PartitionException("Duplicate record ID");
        }

        const std::string destination = route(record.key);

        storage.at(destination).emplace(record.id, record);
        recordIndex.emplace(record.id, destination);

        return destination;
    }

    std::vector<std::string> pruneRange(
        long long lower,
        long long upper
    ) const {
        if (type != PartitionType::RANGE) {
            throw PartitionException("Range pruning not supported");
        }

        if (lower >= upper) {
            throw PartitionException("Invalid query interval");
        }

        std::vector<std::string> selected;

        for (const auto& entry : partitions) {
            const Partition& p = entry.second;

            if (
                p.isDefault ||
                (p.lower < upper && lower < p.upper)
            ) {
                selected.push_back(entry.first);
            }
        }

        return selected;
    }

    std::vector<Record> query(
        const std::vector<std::string>& selected = {}
    ) const {
        std::vector<Record> result;

        if (selected.empty()) {
            for (const auto& partition : storage) {
                for (const auto& record : partition.second) {
                    result.push_back(record.second);
                }
            }
        } else {
            for (const std::string& name : selected) {
                auto found = storage.find(name);

                if (found == storage.end()) {
                    throw PartitionException("Unknown partition");
                }

                for (const auto& record : found->second) {
                    result.push_back(record.second);
                }
            }
        }

        std::sort(
            result.begin(),
            result.end(),
            [](const Record& a, const Record& b) {
                return a.id < b.id;
            }
        );

        return result;
    }

    std::string moveRecord(
        std::uint64_t id,
        long long newKey
    ) {
        auto index = recordIndex.find(id);

        if (index == recordIndex.end()) {
            throw PartitionException("Record not found");
        }

        const std::string oldName = index->second;
        const std::string newName = route(newKey);

        Record updated = storage.at(oldName).at(id);
        updated.key = newKey;

        if (oldName != newName) {
            storage.at(oldName).erase(id);
            storage.at(newName).emplace(id, updated);
        } else {
            storage.at(oldName).at(id) = updated;
        }

        index->second = newName;

        return newName;
    }

    bool erase(std::uint64_t id) {
        auto index = recordIndex.find(id);

        if (index == recordIndex.end()) {
            return false;
        }

        storage.at(index->second).erase(id);
        recordIndex.erase(index);

        return true;
    }

    std::vector<PartitionStats> statistics() const {
        std::vector<PartitionStats> result;

        for (const auto& partition : storage) {
            result.push_back({
                partition.first,
                partition.second.size()
            });
        }

        return result;
    }

    void printStatistics() const {
        std::cout << "\nPartition statistics\n";

        for (const auto& stat : statistics()) {
            std::cout
                << std::left << std::setw(20) << stat.name
                << stat.records << " records\n";
        }
    }
};

PartitionEngine buildRangeEngine() {
    PartitionEngine engine(PartitionType::RANGE);

    engine.addPartition(Partition::range("orders_2026_q1", 0, 1000));
    engine.addPartition(Partition::range("orders_2026_q2", 1000, 2000));
    engine.addPartition(Partition::range("orders_2026_q3", 2000, 3000));

    engine.addPartition(
        Partition::defaultPartition(
            "orders_default",
            PartitionType::RANGE
        )
    );

    return engine;
}

PartitionEngine buildListEngine() {
    PartitionEngine engine(PartitionType::LIST);

    engine.addPartition(
        Partition::list("north", {1, 2, 3})
    );

    engine.addPartition(
        Partition::list("south", {4, 5, 6})
    );

    engine.addPartition(
        Partition::list("west", {7, 8, 9})
    );

    engine.addPartition(
        Partition::defaultPartition(
            "other",
            PartitionType::LIST
        )
    );

    return engine;
}

PartitionEngine buildHashEngine() {
    PartitionEngine engine(PartitionType::HASH);

    for (int remainder = 0; remainder < 4; ++remainder) {
        engine.addPartition(
            Partition::hash(
                "tenant_" + std::to_string(remainder),
                4,
                remainder
            )
        );
    }

    return engine;
}

int main() {
    try {
        std::cout << "RANGE PARTITIONING\n";

        auto ranges = buildRangeEngine();

        for (long long id : {100, 1100, 2100, 3500}) {
            std::string destination = ranges.insert({
                static_cast<std::uint64_t>(id),
                id,
                "order_payload"
            });

            std::cout << id << " -> " << destination << '\n';
        }

        auto selected = ranges.pruneRange(900, 2200);

        std::cout << "\nPruned partitions:\n";

        for (const auto& name : selected) {
            std::cout << name << '\n';
        }

        auto records = ranges.query(selected);

        std::cout << "\nSelected records:\n";

        for (const auto& record : records) {
            std::cout << record.id << " : " << record.key << '\n';
        }

        std::cout << "\nLIST PARTITIONING\n";

        auto lists = buildListEngine();

        for (long long region : {1, 2, 4, 7, 99}) {
            std::cout
                << region << " -> "
                << lists.insert({
                    static_cast<std::uint64_t>(region),
                    region,
                    "regional_order"
                })
                << '\n';
        }

        std::cout << "\nHASH PARTITIONING\n";

        auto hashes = buildHashEngine();

        for (long long tenant : {101, 102, 103, 104, 105, 106}) {
            std::cout
                << tenant << " -> "
                << hashes.insert({
                    static_cast<std::uint64_t>(tenant),
                    tenant,
                    "tenant_data"
                })
                << '\n';
        }

        std::cout << "\nRECORD MIGRATION\n";

        std::cout
            << "Tenant 101 moved to "
            << hashes.moveRecord(101, 205)
            << '\n';

        std::cout
            << "Delete tenant 102: "
            << std::boolalpha
            << hashes.erase(102)
            << '\n';

        std::cout << "\nHASH PARTITION STATISTICS\n";
        hashes.printStatistics();

        std::cout << "\nVALIDATION TESTS\n";

        try {
            hashes.insert({101, 500, "duplicate"});
        } catch (const PartitionException& error) {
            std::cout << "Expected error: " << error.what() << '\n';
        }

        try {
            ranges.addPartition(
                Partition::range("invalid", 500, 1500)
            );
        } catch (const PartitionException& error) {
            std::cout << "Expected error: " << error.what() << '\n';
        }

        try {
            ranges.pruneRange(2000, 1000);
        } catch (const PartitionException& error) {
            std::cout << "Expected error: " << error.what() << '\n';
        }

        std::cout << "\nAll operations completed.\n";

    } catch (const std::exception& error) {
        std::cerr << "Fatal error: " << error.what() << '\n';
        return 1;
    }

    return 0;
}
