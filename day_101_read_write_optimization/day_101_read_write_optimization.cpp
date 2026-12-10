#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <map>
#include <optional>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

/*
 * Read/Write Optimization: Repository-independent database
 * workload routing and merge-independent consistency engine.
 *
 * C++17, standard library only.
 *
 * Features:
 * - Primary-only write processing.
 * - Multiple read replicas.
 * - Weighted replica selection.
 * - Strong, bounded, eventual and read-your-writes consistency.
 * - Replication lag tracking.
 * - Optimistic concurrency.
 * - Idempotency.
 * - Replica health and automatic fallback.
 * - Workload metrics.
 */

using Clock = std::chrono::steady_clock;

enum class Consistency {
    Strong,
    Bounded,
    Eventual,
    ReadYourWrites
};

enum class NodeStatus {
    Healthy,
    Degraded,
    Offline
};

enum class NodeRole {
    Primary,
    Replica
};

class DatabaseError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

class ValidationError : public DatabaseError {
public:
    using DatabaseError::DatabaseError;
};

class VersionConflict : public DatabaseError {
public:
    using DatabaseError::DatabaseError;
};

class ReplicaUnavailable : public DatabaseError {
public:
    using DatabaseError::DatabaseError;
};

struct Record {
    std::uint64_t id;
    std::string customer;
    double amount;
    std::uint64_t version;
};

struct Metrics {
    std::uint64_t reads = 0;
    std::uint64_t writes = 0;
    std::uint64_t primaryReads = 0;
    std::uint64_t replicaReads = 0;
    std::uint64_t fallbacks = 0;
    std::uint64_t staleReads = 0;
    std::uint64_t conflicts = 0;
    double totalLatencyMs = 0.0;

    double replicaPercentage() const {
        const auto total = primaryReads + replicaReads;

        return total == 0
            ? 0.0
            : 100.0 * replicaReads / total;
    }
};

struct DatabaseNode {
    std::string name;
    NodeRole role;
    NodeStatus status = NodeStatus::Healthy;
    std::uint64_t appliedVersion = 0;
    std::map<std::uint64_t, Record> records;
    std::size_t weight = 1;
    Clock::time_point lastHeartbeat = Clock::now();

    bool available() const {
        return status == NodeStatus::Healthy &&
            Clock::now() - lastHeartbeat <
                std::chrono::seconds(60);
    }
};

class DatabaseCluster {
private:
    DatabaseNode primary{
        "primary-01", NodeRole::Primary
    };

    std::vector<DatabaseNode> replicas{
        {"replica-01", NodeRole::Replica,
         NodeStatus::Healthy, 0, {}, 3},
        {"replica-02", NodeRole::Replica,
         NodeStatus::Healthy, 0, {}, 2},
        {"replica-03", NodeRole::Replica,
         NodeStatus::Healthy, 0, {}, 1}
    };

    std::unordered_map<std::string, Record> idempotency;
    std::uint64_t nextId = 1;
    std::uint64_t version = 0;
    std::size_t rotation = 0;
    Metrics metrics;

    static void validateCustomer(const std::string& customer) {
        if (customer.empty() || customer.size() > 100) {
            throw ValidationError("Invalid customer name.");
        }
    }

    static void validateAmount(double amount) {
        if (!std::isfinite(amount) ||
            amount <= 0.0 ||
            amount > 1'000'000'000.0) {
            throw ValidationError("Invalid transaction amount.");
        }
    }

    DatabaseNode* chooseReplica(std::uint64_t minimumVersion) {
        std::vector<DatabaseNode*> eligible;

        std::size_t totalWeight = 0;

        for (auto& replica : replicas) {
            if (replica.available() &&
                replica.appliedVersion >= minimumVersion) {
                eligible.push_back(&replica);
                totalWeight += replica.weight;
            }
        }

        if (eligible.empty()) {
            return nullptr;
        }

        rotation = (rotation + 1) % totalWeight;

        std::size_t position = rotation;

        for (auto* replica : eligible) {
            if (position < replica->weight) {
                return replica;
            }

            position -= replica->weight;
        }

        return eligible.back();
    }

public:
    Record write(
        const std::string& customerInput,
        double amount,
        const std::string& key,
        std::optional<std::uint64_t> expectedVersion = std::nullopt
    ) {
        const auto started = Clock::now();

        const std::string customer = customerInput;

        validateCustomer(customer);
        validateAmount(amount);

        if (key.empty() || key.size() > 128) {
            throw ValidationError("Invalid idempotency key.");
        }

        auto existing = idempotency.find(key);

        if (existing != idempotency.end()) {
            if (existing->second.customer != customer ||
                existing->second.amount != amount) {
                throw ValidationError(
                    "Idempotency key reused with different input."
                );
            }

            return existing->second;
        }

        if (!primary.available()) {
            throw DatabaseError("Primary is unavailable.");
        }

        if (expectedVersion && *expectedVersion != version) {
            metrics.conflicts++;
            throw VersionConflict("Primary version changed.");
        }

        Record record{
            nextId++,
            customer,
            amount,
            ++version
        };

        primary.records.emplace(record.id, record);
        primary.appliedVersion = version;

        idempotency.emplace(key, record);

        metrics.writes++;

        metrics.totalLatencyMs +=
            std::chrono::duration<double, std::milli>(
                Clock::now() - started
            ).count();

        return record;
    }

    std::size_t replicate(
        const std::optional<std::string>& replicaName = std::nullopt
    ) {
        std::size_t updated = 0;

        bool found = !replicaName.has_value();

        for (auto& replica : replicas) {
            if (replicaName && replica.name != *replicaName) {
                continue;
            }

            found = true;

            if (replica.status == NodeStatus::Offline) {
                continue;
            }

            // The snapshot copies one committed primary state.
            replica.records = primary.records;
            replica.appliedVersion = primary.appliedVersion;
            replica.lastHeartbeat = Clock::now();

            ++updated;
        }

        if (!found) {
            throw ValidationError("Unknown replica.");
        }

        return updated;
    }

    std::optional<Record> read(
        std::uint64_t id,
        Consistency consistency = Consistency::Eventual,
        std::uint64_t maxLagVersions = 0,
        std::uint64_t lastWriteVersion = 0,
        bool allowFallback = true
    ) {
        const auto started = Clock::now();

        if (id == 0) {
            throw ValidationError("Record ID must be positive.");
        }

        DatabaseNode* selected = nullptr;

        if (consistency == Consistency::Strong) {
            selected = &primary;
        } else {
            std::uint64_t minimumVersion = 0;

            if (consistency == Consistency::Bounded) {
                minimumVersion =
                    version > maxLagVersions
                        ? version - maxLagVersions
                        : 0;
            } else if (
                consistency == Consistency::ReadYourWrites
            ) {
                minimumVersion = lastWriteVersion;
            }

            selected = chooseReplica(minimumVersion);
        }

        if (!selected) {
            if (!allowFallback) {
                throw ReplicaUnavailable(
                    "No replica satisfies consistency policy."
                );
            }

            if (!primary.available()) {
                throw DatabaseError("Primary is unavailable.");
            }

            selected = &primary;

            if (consistency != Consistency::Strong) {
                metrics.fallbacks++;
            }
        }

        if (!selected->available()) {
            throw DatabaseError("Selected node is unavailable.");
        }

        if (selected->role == NodeRole::Primary) {
            metrics.primaryReads++;
        } else {
            metrics.replicaReads++;
        }

        auto iterator = selected->records.find(id);

        std::optional<Record> result;

        if (iterator != selected->records.end()) {
            result = iterator->second;

            if (result->version < version) {
                metrics.staleReads++;
            }
        }

        metrics.reads++;

        metrics.totalLatencyMs +=
            std::chrono::duration<double, std::milli>(
                Clock::now() - started
            ).count();

        return result;
    }

    void setStatus(
        const std::string& name,
        NodeStatus status
    ) {
        if (primary.name == name) {
            primary.status = status;
            if (status != NodeStatus::Offline) {
                primary.lastHeartbeat = Clock::now();
            }
            return;
        }

        for (auto& replica : replicas) {
            if (replica.name == name) {
                replica.status = status;

                if (status != NodeStatus::Offline) {
                    replica.lastHeartbeat = Clock::now();
                }

                return;
            }
        }

        throw ValidationError("Unknown database node.");
    }

    void printHealth() const {
        auto printNode = [&](const DatabaseNode& node) {
            const auto lag =
                node.role == NodeRole::Replica
                    ? version - node.appliedVersion
                    : 0;

            std::cout
                << std::left << std::setw(14) << node.name
                << " version=" << std::setw(4)
                << node.appliedVersion
                << " lag=" << std::setw(4) << lag
                << " available=" << std::boolalpha
                << node.available() << '\n';
        };

        printNode(primary);

        for (const auto& replica : replicas) {
            printNode(replica);
        }
    }

    void printMetrics() const {
        const auto total = metrics.reads + metrics.writes;

        std::cout
            << "\nWorkload metrics\n"
            << "Reads: " << metrics.reads << '\n'
            << "Writes: " << metrics.writes << '\n'
            << "Primary reads: " << metrics.primaryReads << '\n'
            << "Replica reads: " << metrics.replicaReads << '\n'
            << "Replica read percentage: "
            << std::fixed << std::setprecision(2)
            << metrics.replicaPercentage() << "%\n"
            << "Fallbacks: " << metrics.fallbacks << '\n'
            << "Stale reads: " << metrics.staleReads << '\n'
            << "Average latency: "
            << (total
                ? metrics.totalLatencyMs / total
                : 0.0)
            << " ms\n";
    }

    std::uint64_t currentVersion() const {
        return version;
    }
};

static void require(
    bool condition,
    const std::string& message
) {
    if (!condition) {
        throw std::runtime_error("Test failed: " + message);
    }
}

int main() {
    try {
        DatabaseCluster cluster;

        std::cout
            << "READ/WRITE WORKLOAD SEPARATION ENGINE\n\n";

        Record first = cluster.write(
            "Northwind Ltd",
            12500.50,
            "order-001"
        );

        // Identical retries return the original committed record.
        Record retry = cluster.write(
            "Northwind Ltd",
            12500.50,
            "order-001"
        );

        require(first.id == retry.id, "Idempotency");

        // Strong consistency must read from the primary.
        auto strong = cluster.read(
            first.id,
            Consistency::Strong
        );

        require(strong.has_value(), "Strong read");

        // Replica has not received the committed transaction.
        auto stale = cluster.read(
            first.id,
            Consistency::Eventual
        );

        require(!stale.has_value(), "Initial replica lag");

        // Synchronize all replicas.
        require(cluster.replicate() == 3, "Replication count");

        auto eventual = cluster.read(
            first.id,
            Consistency::Eventual
        );

        require(eventual.has_value(), "Eventual read");

        auto bounded = cluster.read(
            first.id,
            Consistency::Bounded,
            0
        );

        require(bounded.has_value(), "Bounded consistency");

        auto readYourWrites = cluster.read(
            first.id,
            Consistency::ReadYourWrites,
            0,
            first.version
        );

        require(readYourWrites.has_value(), "Read-your-writes");

        // Create a new version without synchronizing replicas.
        Record second = cluster.write(
            "Contoso Ltd",
            4500.00,
            "order-002"
        );

        // Zero-lag replica selection must fail.
        try {
            cluster.read(
                second.id,
                Consistency::Bounded,
                0,
                0,
                false
            );

            throw std::runtime_error(
                "Stale replica unexpectedly accepted."
            );
        } catch (const ReplicaUnavailable&) {
            std::cout << "Stale replica correctly rejected.\n";
        }

        // Synchronize only one replica.
        cluster.replicate("replica-02");

        auto synchronized = cluster.read(
            second.id,
            Consistency::Bounded,
            0,
            0,
            false
        );

        require(synchronized.has_value(), "Synchronized replica");

        // Replica failure must not block primary writes.
        cluster.setStatus("replica-01", NodeStatus::Offline);

        Record third = cluster.write(
            "Fabrikam Ltd",
            900.00,
            "order-003"
        );

        require(third.id > second.id, "Primary write after failure");

        // Optimistic concurrency must reject an old version.
        try {
            cluster.write(
                "Conflict Ltd",
                200,
                "order-004",
                1
            );

            throw std::runtime_error(
                "Version conflict was not detected."
            );
        } catch (const VersionConflict&) {
            std::cout << "Version conflict correctly detected.\n";
        }

        // Conflicting idempotency keys are rejected.
        try {
            cluster.write(
                "Another Customer",
                300,
                "order-001"
            );

            throw std::runtime_error(
                "Conflicting retry was accepted."
            );
        } catch (const ValidationError&) {
            std::cout << "Conflicting retry correctly rejected.\n";
        }

        // Invalid amounts are rejected.
        try {
            cluster.write(
                "Invalid Ltd",
                -100,
                "invalid-001"
            );

            throw std::runtime_error(
                "Invalid amount was accepted."
            );
        } catch (const ValidationError&) {
            std::cout << "Invalid amount correctly rejected.\n";
        }

        std::cout << "\nDatabase node health\n";
        cluster.printHealth();

        cluster.printMetrics();

        std::cout << "\nAll C++17 tests passed.\n";

        return 0;
    } catch (const std::exception& error) {
        std::cerr << "Fatal error: " << error.what() << '\n';
        return 1;
    }
}
