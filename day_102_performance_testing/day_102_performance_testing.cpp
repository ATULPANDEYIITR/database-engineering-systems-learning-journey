#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <exception>
#include <iomanip>
#include <iostream>
#include <limits>
#include <numeric>
#include <random>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

using Clock = std::chrono::steady_clock;

enum class Operation {
    INSERT,
    LOOKUP,
    UPDATE,
    DELETE
};

enum class WorkloadDistribution {
    UNIFORM,
    READ_HEAVY,
    WRITE_HEAVY,
    BURST
};

struct BenchmarkConfig {
    std::size_t operations = 100000;
    std::size_t initial_records = 20000;
    std::uint64_t seed = 42;
    WorkloadDistribution distribution =
        WorkloadDistribution::READ_HEAVY;

    void validate() const {
        if (operations == 0 || operations > 10000000) {
            throw std::invalid_argument(
                "Operations must be between 1 and 10000000."
            );
        }

        if (initial_records == 0 || initial_records > 1000000) {
            throw std::invalid_argument(
                "Initial records must be between 1 and 1000000."
            );
        }
    }
};

struct OperationResult {
    Operation operation;
    double latency_us;
    bool successful;
};

struct BenchmarkMetrics {
    std::size_t total = 0;
    std::size_t successful = 0;
    std::size_t failed = 0;
    double throughput = 0;
    double elapsed_seconds = 0;
    double mean_latency = 0;
    double p50 = 0;
    double p90 = 0;
    double p95 = 0;
    double p99 = 0;
    double maximum_latency = 0;
};

class DataStore {
private:
    std::unordered_map<std::uint64_t, std::uint64_t> records;

public:
    explicit DataStore(std::size_t capacity) {
        records.reserve(capacity);
    }

    bool insert(std::uint64_t key, std::uint64_t value) {
        return records.emplace(key, value).second;
    }

    bool lookup(std::uint64_t key) const {
        return records.find(key) != records.end();
    }

    bool update(std::uint64_t key, std::uint64_t value) {
        auto it = records.find(key);

        if (it == records.end()) return false;

        it->second = value;
        return true;
    }

    bool remove(std::uint64_t key) {
        return records.erase(key) == 1;
    }

    std::size_t size() const {
        return records.size();
    }
};

class WorkloadGenerator {
private:
    std::mt19937_64 random;
    std::uniform_int_distribution<int> percentage{0, 99};
    std::uniform_int_distribution<std::uint64_t> key_distribution{
        1, std::numeric_limits<std::uint64_t>::max()
    };

public:
    explicit WorkloadGenerator(std::uint64_t seed) : random(seed) {}

    Operation next_operation(WorkloadDistribution distribution) {
        const int value = percentage(random);

        switch (distribution) {
            case WorkloadDistribution::READ_HEAVY:
                if (value < 80) return Operation::LOOKUP;
                if (value < 90) return Operation::UPDATE;
                if (value < 95) return Operation::INSERT;
                return Operation::DELETE;

            case WorkloadDistribution::WRITE_HEAVY:
                if (value < 20) return Operation::LOOKUP;
                if (value < 55) return Operation::INSERT;
                if (value < 80) return Operation::UPDATE;
                return Operation::DELETE;

            case WorkloadDistribution::BURST:
                if (value < 60) return Operation::INSERT;
                if (value < 85) return Operation::LOOKUP;
                if (value < 95) return Operation::UPDATE;
                return Operation::DELETE;

            default:
                return static_cast<Operation>(value % 4);
        }
    }

    std::uint64_t next_key() {
        return key_distribution(random);
    }
};

class MetricsCalculator {
private:
    static double percentile(
        const std::vector<double>& sorted,
        double fraction
    ) {
        if (sorted.empty()) return 0;

        const std::size_t index = std::min(
            sorted.size() - 1,
            static_cast<std::size_t>(
                std::ceil(fraction * sorted.size())
            ) - 1
        );

        return sorted[index];
    }

public:
    static BenchmarkMetrics calculate(
        const std::vector<OperationResult>& results,
        double elapsed_seconds
    ) {
        if (elapsed_seconds <= 0) {
            throw std::invalid_argument(
                "Elapsed time must be positive."
            );
        }

        BenchmarkMetrics metrics;
        metrics.total = results.size();
        metrics.elapsed_seconds = elapsed_seconds;

        std::vector<double> latencies;
        latencies.reserve(results.size());

        double total_latency = 0;

        for (const auto& result : results) {
            latencies.push_back(result.latency_us);
            total_latency += result.latency_us;

            if (result.successful) {
                ++metrics.successful;
            } else {
                ++metrics.failed;
            }
        }

        if (!latencies.empty()) {
            std::sort(latencies.begin(), latencies.end());

            metrics.mean_latency =
                total_latency / latencies.size();

            metrics.p50 = percentile(latencies, 0.50);
            metrics.p90 = percentile(latencies, 0.90);
            metrics.p95 = percentile(latencies, 0.95);
            metrics.p99 = percentile(latencies, 0.99);
            metrics.maximum_latency = latencies.back();
        }

        metrics.throughput =
            metrics.total / elapsed_seconds;

        return metrics;
    }
};

class BenchmarkEngine {
private:
    BenchmarkConfig config;
    DataStore store;
    WorkloadGenerator generator;

    static OperationResult execute(
        DataStore& store,
        Operation operation,
        std::uint64_t key,
        std::uint64_t value
    ) {
        const auto start = Clock::now();
        bool successful = false;

        switch (operation) {
            case Operation::INSERT:
                successful = store.insert(key, value);
                break;

            case Operation::LOOKUP:
                successful = store.lookup(key);
                break;

            case Operation::UPDATE:
                successful = store.update(key, value);
                break;

            case Operation::DELETE:
                successful = store.remove(key);
                break;
        }

        const auto end = Clock::now();

        const double latency =
            std::chrono::duration<double, std::micro>(
                end - start
            ).count();

        return {operation, latency, successful};
    }

public:
    explicit BenchmarkEngine(BenchmarkConfig configuration)
        : config(configuration),
          store(configuration.initial_records +
                configuration.operations),
          generator(configuration.seed) {

        config.validate();

        for (std::size_t i = 1; i <= config.initial_records; ++i) {
            store.insert(i, i * 100);
        }
    }

    std::pair<BenchmarkMetrics, std::size_t> run() {
        std::vector<OperationResult> results;
        results.reserve(config.operations);

        // Warm-up operations are deliberately excluded from measurement.
        for (std::size_t i = 0; i < 5000; ++i) {
            store.lookup(i % config.initial_records + 1);
        }

        const auto start = Clock::now();

        for (std::size_t i = 0; i < config.operations; ++i) {
            const Operation operation =
                generator.next_operation(config.distribution);

            std::uint64_t key;

            if (operation == Operation::INSERT) {
                key = config.initial_records + i + 1;
            } else {
                key = generator.next_key() %
                    (config.initial_records + config.operations) + 1;
            }

            const auto result = execute(
                store,
                operation,
                key,
                static_cast<std::uint64_t>(i * 17 + 1)
            );

            results.push_back(result);
        }

        const auto end = Clock::now();

        const double elapsed =
            std::chrono::duration<double>(end - start).count();

        return {
            MetricsCalculator::calculate(results, elapsed),
            store.size()
        };
    }
};

void run_tests() {
    DataStore store(100);

    if (!store.insert(1, 100)) {
        throw std::runtime_error("Insert test failed.");
    }

    if (store.insert(1, 200)) {
        throw std::runtime_error("Duplicate insert was accepted.");
    }

    if (!store.lookup(1)) {
        throw std::runtime_error("Lookup test failed.");
    }

    if (!store.update(1, 300)) {
        throw std::runtime_error("Update test failed.");
    }

    if (!store.remove(1) || store.lookup(1)) {
        throw std::runtime_error("Delete test failed.");
    }

    if (store.update(999, 1)) {
        throw std::runtime_error("Missing-record update accepted.");
    }

    BenchmarkConfig config;
    config.operations = 1000;
    config.initial_records = 100;
    config.validate();

    std::vector<OperationResult> results{
        {Operation::LOOKUP, 10, true},
        {Operation::INSERT, 20, true},
        {Operation::DELETE, 30, false}
    };

    const auto metrics =
        MetricsCalculator::calculate(results, 1.0);

    if (metrics.total != 3 ||
        metrics.successful != 2 ||
        metrics.failed != 1 ||
        metrics.p95 != 30) {
        throw std::runtime_error("Metrics test failed.");
    }

    std::cout << "All C++ tests passed.\n";
}

void print_report(
    const BenchmarkMetrics& metrics,
    std::size_t final_records
) {
    std::cout << std::fixed << std::setprecision(3);

    std::cout << "\n========== C++ BENCHMARK ==========\n";
    std::cout << "Operations:       " << metrics.total << '\n';
    std::cout << "Successful:       " << metrics.successful << '\n';
    std::cout << "Failed:           " << metrics.failed << '\n';
    std::cout << "Duration:         "
              << metrics.elapsed_seconds << " seconds\n";
    std::cout << "Throughput:       "
              << metrics.throughput << " operations/sec\n";
    std::cout << "Mean latency:     "
              << metrics.mean_latency << " us\n";
    std::cout << "P50 latency:      " << metrics.p50 << " us\n";
    std::cout << "P90 latency:      " << metrics.p90 << " us\n";
    std::cout << "P95 latency:      " << metrics.p95 << " us\n";
    std::cout << "P99 latency:      " << metrics.p99 << " us\n";
    std::cout << "Maximum latency:  "
              << metrics.maximum_latency << " us\n";
    std::cout << "Final records:    " << final_records << '\n';
    std::cout << "==================================\n";
}

int main(int argc, char* argv[]) {
    try {
        if (argc > 1 && std::string(argv[1]) == "--test") {
            run_tests();
            return 0;
        }

        BenchmarkConfig config;

        if (argc > 1) {
            config.operations = std::stoull(argv[1]);
        }

        if (argc > 2) {
            config.initial_records = std::stoull(argv[2]);
        }

        if (argc > 3) {
            const std::string distribution = argv[3];

            if (distribution == "uniform") {
                config.distribution = WorkloadDistribution::UNIFORM;
            } else if (distribution == "read-heavy") {
                config.distribution = WorkloadDistribution::READ_HEAVY;
            } else if (distribution == "write-heavy") {
                config.distribution = WorkloadDistribution::WRITE_HEAVY;
            } else if (distribution == "burst") {
                config.distribution = WorkloadDistribution::BURST;
            } else {
                throw std::invalid_argument(
                    "Unknown workload distribution."
                );
            }
        }

        config.validate();

        BenchmarkEngine engine(config);
        const auto [metrics, final_records] = engine.run();

        print_report(metrics, final_records);

    } catch (const std::exception& error) {
        std::cerr << "Benchmark error: "
                  << error.what() << '\n';
        return 1;
    }

    return 0;
}
