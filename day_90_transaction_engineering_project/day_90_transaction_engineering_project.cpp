#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <exception>
#include <iomanip>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <numeric>
#include <random>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#include <functional>

using namespace std;
using namespace chrono;

enum class TransactionStatus {
    Pending,
    Committed,
    RolledBack,
    Failed
};

string statusName(TransactionStatus status) {
    switch (status) {
        case TransactionStatus::Pending: return "PENDING";
        case TransactionStatus::Committed: return "COMMITTED";
        case TransactionStatus::RolledBack: return "ROLLED_BACK";
        case TransactionStatus::Failed: return "FAILED";
    }
    return "UNKNOWN";
}

struct Account {
    string id;
    int64_t balance;
    uint64_t version = 0;
    mutable mutex mutex_;

    Account(string accountId, int64_t initialBalance)
        : id(move(accountId)), balance(initialBalance) {
        if (id.empty() || balance < 0) {
            throw invalid_argument("Invalid account");
        }
    }

    Account(const Account&) = delete;
    Account& operator=(const Account&) = delete;
};

struct Transaction {
    string id;
    string source;
    string destination;
    int64_t amount;
    TransactionStatus status = TransactionStatus::Pending;
    string error;
    double latencyMs = 0.0;
};

class TransactionEngine {
private:
    map<string, shared_ptr<Account>> accounts_;
    vector<Transaction> transactions_;
    mutable mutex recordsMutex_;
    atomic<uint64_t> nextId_{1};

public:
    explicit TransactionEngine(
        const vector<pair<string, int64_t>>& initialAccounts
    ) {
        for (const auto& [id, balance] : initialAccounts) {
            if (accounts_.count(id)) {
                throw invalid_argument("Duplicate account ID");
            }

            accounts_[id] = make_shared<Account>(id, balance);
        }

        if (accounts_.size() < 2) {
            throw invalid_argument("At least two accounts required");
        }
    }

    shared_ptr<Account> getAccount(const string& id) const {
        auto it = accounts_.find(id);

        if (it == accounts_.end()) {
            throw out_of_range("Account not found: " + id);
        }

        return it->second;
    }

    Transaction transfer(
        const string& sourceId,
        const string& destinationId,
        int64_t amount
    ) {
        const auto start = steady_clock::now();

        Transaction transaction;
        transaction.id = "TX-" + to_string(nextId_++);
        transaction.source = sourceId;
        transaction.destination = destinationId;
        transaction.amount = amount;

        try {
            if (amount <= 0) {
                throw invalid_argument("Amount must be positive");
            }

            if (sourceId == destinationId) {
                throw invalid_argument("Self-transfer prohibited");
            }

            auto source = getAccount(sourceId);
            auto destination = getAccount(destinationId);

            // std::scoped_lock acquires both mutexes without
            // requiring application-managed lock ordering.
            {
                scoped_lock lock(source->mutex_, destination->mutex_);

                const uint64_t sourceVersion = source->version;
                const uint64_t destinationVersion = destination->version;

                if (source->balance < amount) {
                    throw runtime_error("Insufficient funds");
                }

                if (
                    destination->balance >
                    numeric_limits<int64_t>::max() - amount
                ) {
                    throw overflow_error("Destination balance overflow");
                }

                const int64_t newSource = source->balance - amount;
                const int64_t newDestination =
                    destination->balance + amount;

                if (
                    source->version != sourceVersion ||
                    destination->version != destinationVersion
                ) {
                    throw runtime_error("Concurrent modification");
                }

                source->balance = newSource;
                destination->balance = newDestination;

                ++source->version;
                ++destination->version;
            }

            transaction.status = TransactionStatus::Committed;

        } catch (const invalid_argument& error) {
            transaction.status = TransactionStatus::RolledBack;
            transaction.error = error.what();

        } catch (const exception& error) {
            transaction.status = TransactionStatus::RolledBack;
            transaction.error = error.what();
        }

        transaction.latencyMs = duration<double, milli>(
            steady_clock::now() - start
        ).count();

        {
            lock_guard<mutex> lock(recordsMutex_);
            transactions_.push_back(transaction);
        }

        return transaction;
    }

    map<string, int64_t> snapshot() const {
        map<string, int64_t> result;

        vector<shared_ptr<Account>> ordered;

        for (const auto& [id, account] : accounts_) {
            ordered.push_back(account);
        }

        vector<unique_lock<mutex>> locks;
        locks.reserve(ordered.size());

        for (const auto& account : ordered) {
            locks.emplace_back(account->mutex_);
        }

        for (const auto& account : ordered) {
            result[account->id] = account->balance;
        }

        return result;
    }

    void validateInvariant(int64_t expectedTotal) const {
        const auto balances = snapshot();

        int64_t total = 0;

        for (const auto& [id, balance] : balances) {
            if (balance < 0) {
                throw logic_error("Negative account balance: " + id);
            }

            if (total > numeric_limits<int64_t>::max() - balance) {
                throw overflow_error("Total balance overflow");
            }

            total += balance;
        }

        if (total != expectedTotal) {
            throw logic_error("Conservation invariant violated");
        }
    }

    void printReport() const {
        vector<Transaction> records;

        {
            lock_guard<mutex> lock(recordsMutex_);
            records = transactions_;
        }

        map<string, size_t> counts;
        double totalLatency = 0.0;
        double maximumLatency = 0.0;

        for (const auto& transaction : records) {
            ++counts[statusName(transaction.status)];
            totalLatency += transaction.latencyMs;
            maximumLatency = max(
                maximumLatency,
                transaction.latencyMs
            );
        }

        cout << "\nTRANSACTION REPORT\n";
        cout << "==============================\n";
        cout << "Total: " << records.size() << '\n';

        for (const auto& [status, count] : counts) {
            cout << status << ": " << count << '\n';
        }

        if (!records.empty()) {
            cout << fixed << setprecision(3);
            cout << "Average latency: "
                 << totalLatency / records.size() << " ms\n";
            cout << "Maximum latency: "
                 << maximumLatency << " ms\n";
        }

        cout << "\nACCOUNT BALANCES\n";

        for (const auto& [id, balance] : snapshot()) {
            cout << id << ": " << balance << '\n';
        }
    }
};

void executeWorkload(
    TransactionEngine& engine,
    int transactionCount,
    int workerCount
) {
    if (transactionCount <= 0 || workerCount <= 0) {
        throw invalid_argument("Invalid workload configuration");
    }

    const vector<string> accountIds = {
        "ACC-001", "ACC-002", "ACC-003", "ACC-004"
    };

    const int64_t initialTotal = 4000000;

    atomic<int> nextTask{0};

    vector<thread> workers;
    const auto start = steady_clock::now();

    for (int worker = 0; worker < workerCount; ++worker) {
        workers.emplace_back([&]() {
            mt19937_64 generator(
                static_cast<uint64_t>(
                    steady_clock::now().time_since_epoch().count()
                ) + hash<thread::id>{}(this_thread::get_id())
            );

            uniform_int_distribution<int> amountDistribution(1, 5000);

            while (true) {
                const int index = nextTask.fetch_add(1);

                if (index >= transactionCount) {
                    break;
                }

                const int sourceIndex = index % accountIds.size();
                const int destinationIndex =
                    (sourceIndex + 1) % accountIds.size();

                engine.transfer(
                    accountIds[sourceIndex],
                    accountIds[destinationIndex],
                    amountDistribution(generator)
                );
            }
        });
    }

    for (auto& worker : workers) {
        worker.join();
    }

    const double elapsed = duration<double>(
        steady_clock::now() - start
    ).count();

    engine.validateInvariant(initialTotal);

    cout << "\nWORKLOAD METRICS\n";
    cout << "Transactions: " << transactionCount << '\n';
    cout << "Workers: " << workerCount << '\n';
    cout << fixed << setprecision(2);
    cout << "Elapsed seconds: " << elapsed << '\n';
    cout << "Throughput: "
         << transactionCount / elapsed
         << " transactions/second\n";
}

void runTests() {
    TransactionEngine engine({
        {"ACC-001", 1000000},
        {"ACC-002", 1000000},
        {"ACC-003", 1000000},
        {"ACC-004", 1000000}
    });

    constexpr int64_t initialTotal = 4000000;

    // Successful transfer.
    auto success = engine.transfer(
        "ACC-001", "ACC-002", 10000
    );

    if (success.status != TransactionStatus::Committed) {
        throw runtime_error("Successful transfer test failed");
    }

    // Failed transaction must preserve account balances.
    const auto before = engine.snapshot();

    auto failure = engine.transfer(
        "ACC-001", "ACC-002", 999999999
    );

    if (failure.status != TransactionStatus::RolledBack) {
        throw runtime_error("Insufficient funds test failed");
    }

    const auto after = engine.snapshot();

    if (before != after) {
        throw runtime_error("Rollback invariant failed");
    }

    // Invalid amount.
    auto invalid = engine.transfer(
        "ACC-001", "ACC-002", -100
    );

    if (invalid.status != TransactionStatus::RolledBack) {
        throw runtime_error("Negative amount was accepted");
    }

    executeWorkload(engine, 10000, 12);

    engine.validateInvariant(initialTotal);
    engine.printReport();

    cout << "\nALL TESTS PASSED\n";
}

int main() {
    try {
        runTests();
        return 0;
    } catch (const exception& error) {
        cerr << "FATAL ERROR: " << error.what() << '\n';
        return 1;
    }
}
