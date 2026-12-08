#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

using Clock = std::chrono::steady_clock;
using Milliseconds = std::chrono::milliseconds;

enum class ConnectionState {
    IDLE,
    ACTIVE,
    CLOSED
};

enum class CheckStatus {
    PASS,
    FAIL,
    PENDING
};

enum class ReviewState {
    APPROVED,
    CHANGES_REQUESTED,
    COMMENTED
};

struct Connection {
    std::uint64_t id;
    Clock::time_point createdAt;
    Clock::time_point lastUsedAt;
    ConnectionState state;
    bool healthy;
    std::uint64_t usageCount;

    explicit Connection(std::uint64_t identifier)
        : id(identifier),
          createdAt(Clock::now()),
          lastUsedAt(Clock::now()),
          state(ConnectionState::IDLE),
          healthy(true),
          usageCount(0) {}

    bool validate() const {
        return healthy && state != ConnectionState::CLOSED;
    }

    void execute(const std::string& query) {
        if (state != ConnectionState::ACTIVE) {
            throw std::runtime_error(
                "Connection is not active"
            );
        }

        if (!validate()) {
            throw std::runtime_error(
                "Connection health validation failed"
            );
        }

        if (query.empty()) {
            throw std::invalid_argument(
                "Query cannot be empty"
            );
        }

        ++usageCount;
        lastUsedAt = Clock::now();
    }

    void close() {
        state = ConnectionState::CLOSED;
        healthy = false;
    }
};

struct PoolConfig {
    std::size_t minSize = 2;
    std::size_t maxSize = 5;
    Milliseconds acquireTimeout{1000};
    Milliseconds idleTimeout{60000};
    Milliseconds maxLifetime{300000};

    void validate() const {
        if (maxSize == 0 || minSize > maxSize) {
            throw std::invalid_argument(
                "Invalid pool capacity"
            );
        }

        if (
            acquireTimeout.count() <= 0 ||
            idleTimeout.count() <= 0 ||
            maxLifetime.count() <= 0
        ) {
            throw std::invalid_argument(
                "Timeout values must be positive"
            );
        }
    }
};

struct PoolMetrics {
    std::uint64_t created = 0;
    std::uint64_t destroyed = 0;
    std::uint64_t acquired = 0;
    std::uint64_t failed = 0;
    std::size_t peakActive = 0;
};

class ConnectionPool {
private:
    PoolConfig config;
    std::deque<std::shared_ptr<Connection>> idle;

    std::map<
        std::uint64_t,
        std::shared_ptr<Connection>
    > active;

    mutable std::mutex mutex;
    std::condition_variable available;

    std::size_t total = 0;
    std::uint64_t nextId = 1;
    bool closed = false;

    PoolMetrics metrics;

    std::shared_ptr<Connection> createConnection() {
        if (total >= config.maxSize) {
            throw std::runtime_error(
                "Connection capacity exhausted"
            );
        }

        auto connection =
            std::make_shared<Connection>(nextId++);

        ++total;
        ++metrics.created;

        return connection;
    }

    bool expired(const Connection& connection) const {
        const auto now = Clock::now();

        return (
            now - connection.createdAt > config.maxLifetime ||
            now - connection.lastUsedAt > config.idleTimeout
        );
    }

    void destroy(
        const std::shared_ptr<Connection>& connection
    ) {
        if (connection->state == ConnectionState::CLOSED) {
            return;
        }

        connection->close();
        --total;
        ++metrics.destroyed;
    }

    void replenish() {
        while (
            total < config.minSize &&
            total < config.maxSize
        ) {
            idle.push_back(createConnection());
        }
    }

    std::shared_ptr<Connection> getIdle() {
        while (!idle.empty()) {
            auto connection = idle.front();
            idle.pop_front();

            if (
                expired(*connection) ||
                !connection->validate()
            ) {
                destroy(connection);
                continue;
            }

            return connection;
        }

        return nullptr;
    }

public:
    explicit ConnectionPool(PoolConfig configuration)
        : config(configuration) {

        config.validate();

        for (std::size_t i = 0; i < config.minSize; ++i) {
            idle.push_back(createConnection());
        }
    }

    ConnectionPool(const ConnectionPool&) = delete;
    ConnectionPool& operator=(const ConnectionPool&) = delete;

    std::shared_ptr<Connection> acquire() {
        std::unique_lock<std::mutex> lock(mutex);

        const auto deadline =
            Clock::now() + config.acquireTimeout;

        while (true) {
            if (closed) {
                throw std::runtime_error("Pool is closed");
            }

            auto connection = getIdle();

            if (!connection && total < config.maxSize) {
                connection = createConnection();
            }

            if (connection) {
                connection->state = ConnectionState::ACTIVE;
                connection->lastUsedAt = Clock::now();

                active.emplace(
                    connection->id,
                    connection
                );

                ++metrics.acquired;

                metrics.peakActive = std::max(
                    metrics.peakActive,
                    active.size()
                );

                return connection;
            }

            if (
                available.wait_until(lock, deadline)
                == std::cv_status::timeout
            ) {
                ++metrics.failed;

                throw std::runtime_error(
                    "Connection acquisition timed out"
                );
            }
        }
    }

    void release(
        const std::shared_ptr<Connection>& connection
    ) {
        if (!connection) {
            throw std::invalid_argument(
                "Null connection"
            );
        }

        std::lock_guard<std::mutex> lock(mutex);

        auto iterator = active.find(connection->id);

        if (
            iterator == active.end() ||
            iterator->second.get() != connection.get()
        ) {
            throw std::runtime_error(
                "Connection ownership violation"
            );
        }

        active.erase(iterator);

        if (
            closed ||
            !connection->validate() ||
            expired(*connection)
        ) {
            destroy(connection);
        } else {
            connection->state = ConnectionState::IDLE;
            connection->lastUsedAt = Clock::now();
            idle.push_back(connection);
        }

        if (!closed) {
            replenish();
        }

        available.notify_one();
    }

    template <typename Function>
    auto withConnection(Function operation)
        -> decltype(operation(
            std::declval<Connection&>()
        )) {

        auto connection = acquire();

        try {
            auto result = operation(*connection);
            release(connection);
            return result;
        } catch (...) {
            release(connection);
            throw;
        }
    }

    void invalidate(std::uint64_t id) {
        std::lock_guard<std::mutex> lock(mutex);

        auto activeIt = active.find(id);

        if (activeIt != active.end()) {
            activeIt->second->healthy = false;
            return;
        }

        for (auto& connection : idle) {
            if (connection->id == id) {
                connection->healthy = false;
                return;
            }
        }

        throw std::runtime_error("Unknown connection");
    }

    void maintenance() {
        std::lock_guard<std::mutex> lock(mutex);

        if (closed) return;

        std::deque<std::shared_ptr<Connection>> retained;

        while (!idle.empty()) {
            auto connection = idle.front();
            idle.pop_front();

            if (
                expired(*connection) ||
                !connection->validate()
            ) {
                destroy(connection);
            } else {
                retained.push_back(connection);
            }
        }

        idle.swap(retained);
        replenish();
        available.notify_all();
    }

    void printStatistics() const {
        std::lock_guard<std::mutex> lock(mutex);

        std::cout
            << "\nConnection Pool Statistics\n"
            << "Total: " << total << '\n'
            << "Idle: " << idle.size() << '\n'
            << "Active: " << active.size() << '\n'
            << "Maximum: " << config.maxSize << '\n'
            << "Created: " << metrics.created << '\n'
            << "Destroyed: " << metrics.destroyed << '\n'
            << "Acquired: " << metrics.acquired << '\n'
            << "Failed: " << metrics.failed << '\n'
            << "Peak active: " << metrics.peakActive << '\n';
    }

    void close() {
        std::lock_guard<std::mutex> lock(mutex);

        if (closed) return;

        closed = true;

        for (auto& connection : idle) {
            destroy(connection);
        }

        idle.clear();

        for (auto& entry : active) {
            entry.second->healthy = false;
        }

        available.notify_all();
    }

    ~ConnectionPool() {
        close();
    }
};

struct DatabaseEndpoint {
    std::string name;
    std::size_t maximumConnections;
};

class ConnectionManager {
private:
    std::map<
        std::string,
        std::unique_ptr<ConnectionPool>
    > pools;

public:
    void registerPool(
        const std::string& name,
        PoolConfig config
    ) {
        if (name.empty() || pools.count(name)) {
            throw std::invalid_argument(
                "Invalid or duplicate pool name"
            );
        }

        pools.emplace(
            name,
            std::make_unique<ConnectionPool>(config)
        );
    }

    ConnectionPool& getPool(const std::string& name) {
        auto iterator = pools.find(name);

        if (iterator == pools.end()) {
            throw std::runtime_error(
                "Pool not registered"
            );
        }

        return *iterator->second;
    }
};

struct RepositoryBranch {
    std::string name;
    std::string headCommit;
};

struct StatusCheck {
    std::string name;
    CheckStatus status;
};

struct Review {
    std::string reviewer;
    ReviewState state;
    bool eligible;
};

struct PullRequest {
    std::string id;
    RepositoryBranch source;
    RepositoryBranch target;
    bool open = true;
    bool draft = false;
    std::vector<Review> reviews;
    std::vector<StatusCheck> checks;
    std::size_t unresolvedDiscussions = 0;
};

struct BranchProtection {
    std::size_t requiredApprovals = 2;
    bool requireChecks = true;
    bool requireConversationsResolved = true;
    bool disallowDirectPush = true;
    bool disallowForcePush = true;
    bool requireLinearHistory = true;
    std::vector<std::string> requiredChecks;
};

struct EligibilityResult {
    bool eligible = false;
    std::vector<std::string> violations;
};

class GovernanceEngine {
public:
    EligibilityResult evaluate(
        const PullRequest& pr,
        const BranchProtection& policy
    ) const {
        EligibilityResult result;

        auto reject = [&](const std::string& reason) {
            result.violations.push_back(reason);
        };

        if (!pr.open) {
            reject("Pull Request is closed");
        }

        if (pr.draft) {
            reject("Draft Pull Request cannot be merged");
        }

        if (pr.source.headCommit.empty()) {
            reject("Source branch has no commit");
        }

        if (pr.target.headCommit.empty()) {
            reject("Target branch has no commit");
        }

        std::map<std::string, ReviewState> latestReviews;

        for (const auto& review : pr.reviews) {
            if (!review.eligible) continue;
            latestReviews[review.reviewer] = review.state;
        }

        std::size_t approvals = 0;
        bool changesRequested = false;

        for (const auto& entry : latestReviews) {
            if (entry.second == ReviewState::APPROVED) {
                ++approvals;
            }

            if (
                entry.second ==
                ReviewState::CHANGES_REQUESTED
            ) {
                changesRequested = true;
            }
        }

        if (approvals < policy.requiredApprovals) {
            reject("Required approvals not satisfied");
        }

        if (changesRequested) {
            reject("Outstanding change request exists");
        }

        if (policy.requireChecks) {
            for (const auto& required : policy.requiredChecks) {
                auto found = std::find_if(
                    pr.checks.begin(),
                    pr.checks.end(),
                    [&](const StatusCheck& check) {
                        return check.name == required;
                    }
                );

                if (
                    found == pr.checks.end() ||
                    found->status != CheckStatus::PASS
                ) {
                    reject(
                        "Required status check failed or missing: "
                        + required
                    );
                }
            }
        }

        if (
            policy.requireConversationsResolved &&
            pr.unresolvedDiscussions > 0
        ) {
            reject("Unresolved review conversations");
        }

        result.eligible = result.violations.empty();

        return result;
    }
};

void runPoolTests() {
    PoolConfig config;
    config.minSize = 1;
    config.maxSize = 2;
    config.acquireTimeout = Milliseconds(100);

    ConnectionPool pool(config);

    auto first = pool.acquire();
    auto second = pool.acquire();

    bool timeoutDetected = false;

    try {
        pool.acquire();
    } catch (const std::runtime_error&) {
        timeoutDetected = true;
    }

    if (!timeoutDetected) {
        throw std::runtime_error("Timeout test failed");
    }

    pool.release(first);
    pool.release(second);

    pool.withConnection(
        [](Connection& connection) {
            connection.execute("SELECT 1");
            return connection.usageCount;
        }
    );

    if (poolStatsPlaceholder) {
    }
}

void runGovernanceDemo() {
    PullRequest pr;

    pr.id = "PR-104";
    pr.source = {"feature/connection-pooling", "commit-a10"};
    pr.target = {"main", "commit-b20"};
    pr.open = true;
    pr.draft = false;
    pr.unresolvedDiscussions = 0;

    pr.reviews = {
        {"reviewer-1", ReviewState::APPROVED, true},
        {"reviewer-2", ReviewState::APPROVED, true}
    };

    pr.checks = {
        {"unit-tests", CheckStatus::PASS},
        {"security-scan", CheckStatus::PASS}
    };

    BranchProtection policy;
    policy.requiredApprovals = 2;
    policy.requiredChecks = {
        "unit-tests",
        "security-scan"
    };

    GovernanceEngine engine;
    auto result = engine.evaluate(pr, policy);

    std::cout << "\nGovernance Evaluation\n";

    if (result.eligible) {
        std::cout << "Pull Request is eligible for merge.\n";
    } else {
        for (const auto& violation : result.violations) {
            std::cout << "- " << violation << '\n';
        }
    }
}

int main() {
    try {
        PoolConfig config;
        config.minSize = 2;
        config.maxSize = 5;
        config.acquireTimeout = Milliseconds(1000);

        ConnectionManager manager;
        manager.registerPool("primary", config);

        auto& pool = manager.getPool("primary");

        std::vector<std::thread> workers;

        for (int i = 0; i < 10; ++i) {
            workers.emplace_back([&pool, i]() {
                try {
                    pool.withConnection(
                        [i](Connection& connection) {
                            connection.execute(
                                "SELECT worker_" +
                                std::to_string(i)
                            );

                            std::this_thread::sleep_for(
                                Milliseconds(50)
                            );

                            return connection.id;
                        }
                    );
                } catch (const std::exception& error) {
                    std::cerr
                        << "Worker " << i
                        << ": " << error.what() << '\n';
                }
            });
        }

        for (auto& worker : workers) {
            worker.join();
        }

        pool.maintenance();
        pool.printStatistics();

        runGovernanceDemo();

        std::cout << "\nC++17 execution completed.\n";

    } catch (const std::exception& error) {
        std::cerr << "Fatal error: " << error.what() << '\n';
        return 1;
    }

    return 0;
}
