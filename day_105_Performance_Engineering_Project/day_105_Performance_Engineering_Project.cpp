#include <algorithm>
#include <chrono>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>

/*
 * Performance Engineering Project
 * Tune a deliberately slow database workload.
 *
 * C++17 standalone workload simulator.
 *
 * Compile:
 *   g++ -std=c++17 -O2 -Wall -Wextra -pedantic \
 *       performance_engineering.cpp -o performance_engineering
 *
 * Run:
 *   ./performance_engineering
 *
 * This implementation simulates database access costs and compares
 * an N+1 lookup strategy against indexed hash-based aggregation.
 * PostgreSQL execution is demonstrated in the SQL implementation.
 */

struct Customer {
    int id;
    std::string name;
};

struct Order {
    int id;
    int customerId;
    double amount;
    std::string status;
};

struct Summary {
    int customerId;
    std::string name;
    int totalOrders = 0;
    double totalAmount = 0.0;
};

constexpr int CUSTOMER_COUNT = 2000;
constexpr int ORDERS_PER_CUSTOMER = 10;
constexpr int BENCHMARK_RUNS = 5;

std::vector<Customer> customers;
std::vector<Order> orders;

void generateData() {
    customers.reserve(CUSTOMER_COUNT);
    orders.reserve(CUSTOMER_COUNT * ORDERS_PER_CUSTOMER);

    int orderId = 1;

    for (int i = 1; i <= CUSTOMER_COUNT; ++i) {
        customers.push_back({
            i,
            "Customer " + std::to_string(i)
        });

        for (int j = 1; j <= ORDERS_PER_CUSTOMER; ++j) {
            const double amount = 50.0 + j * 13.75;

            std::string status;

            if (j % 3 == 0) {
                status = "completed";
            } else if (j % 3 == 1) {
                status = "pending";
            } else {
                status = "cancelled";
            }

            orders.push_back({
                orderId++,
                i,
                amount,
                status
            });
        }
    }
}

std::vector<Summary> slowWorkload() {
    std::vector<Summary> results;
    results.reserve(customers.size());

    // Deliberately performs a full order scan for each customer.
    for (const auto& customer : customers) {
        Summary summary{
            customer.id,
            customer.name,
            0,
            0.0
        };

        for (const auto& order : orders) {
            if (
                order.customerId == customer.id &&
                order.status == "completed"
            ) {
                ++summary.totalOrders;
                summary.totalAmount += order.amount;
            }
        }

        results.push_back(summary);
    }

    return results;
}

std::vector<Summary> optimizedWorkload() {
    // Simulates an indexed lookup and one-pass aggregation.
    std::vector<Summary> results;
    results.reserve(customers.size());

    std::vector<Summary> summaries(CUSTOMER_COUNT + 1);

    for (const auto& customer : customers) {
        summaries[customer.id] = {
            customer.id,
            customer.name,
            0,
            0.0
        };
    }

    for (const auto& order : orders) {
        if (
            order.status == "completed" &&
            order.customerId > 0 &&
            order.customerId <= CUSTOMER_COUNT
        ) {
            auto& summary = summaries[order.customerId];

            ++summary.totalOrders;
            summary.totalAmount += order.amount;
        }
    }

    for (int i = 1; i <= CUSTOMER_COUNT; ++i) {
        results.push_back(summaries[i]);
    }

    return results;
}

struct Benchmark {
    std::string name;
    double averageMs;
    double medianMs;
    double minimumMs;
    double maximumMs;
};

template <typename Function>
Benchmark benchmark(
    const std::string& name,
    Function workload
) {
    std::vector<double> durations;
    durations.reserve(BENCHMARK_RUNS);

    for (int i = 0; i < BENCHMARK_RUNS; ++i) {
        const auto start = std::chrono::steady_clock::now();

        const auto result = workload();

        const auto end = std::chrono::steady_clock::now();

        if (result.size() != customers.size()) {
            throw std::runtime_error("Invalid benchmark result size.");
        }

        const double elapsed =
            std::chrono::duration<double, std::milli>(
                end - start
            ).count();

        durations.push_back(elapsed);
    }

    std::sort(durations.begin(), durations.end());

    const double average =
        std::accumulate(
            durations.begin(),
            durations.end(),
            0.0
        ) / durations.size();

    return {
        name,
        average,
        durations[durations.size() / 2],
        durations.front(),
        durations.back()
    };
}

void printBenchmark(const Benchmark& result) {
    std::cout << "\n" << result.name << "\n";

    std::cout << "Average: "
              << result.averageMs << " ms\n";

    std::cout << "Median:  "
              << result.medianMs << " ms\n";

    std::cout << "Minimum: "
              << result.minimumMs << " ms\n";

    std::cout << "Maximum: "
              << result.maximumMs << " ms\n";
}

bool verifyResults(
    const std::vector<Summary>& baseline,
    const std::vector<Summary>& optimized
) {
    if (baseline.size() != optimized.size()) {
        return false;
    }

    for (std::size_t i = 0; i < baseline.size(); ++i) {
        if (
            baseline[i].customerId != optimized[i].customerId ||
            baseline[i].name != optimized[i].name ||
            baseline[i].totalOrders != optimized[i].totalOrders ||
            std::abs(
                baseline[i].totalAmount -
                optimized[i].totalAmount
            ) > 0.000001
        ) {
            return false;
        }
    }

    return true;
}

int main() {
    try {
        std::cout << std::fixed << std::setprecision(3);

        std::cout << "Performance Engineering Benchmark\n";
        std::cout << std::string(45, '=') << "\n";

        generateData();

        std::cout << "Customers: " << customers.size() << "\n";
        std::cout << "Orders: " << orders.size() << "\n";

        const auto baseline = benchmark(
            "Baseline N+1 workload",
            slowWorkload
        );

        const auto optimized = benchmark(
            "Optimized indexed aggregation",
            optimizedWorkload
        );

        const auto baselineData = slowWorkload();
        const auto optimizedData = optimizedWorkload();

        if (!verifyResults(baselineData, optimizedData)) {
            throw std::runtime_error(
                "Data consistency verification failed."
            );
        }

        printBenchmark(baseline);
        printBenchmark(optimized);

        const double speedup =
            optimized.averageMs > 0
                ? baseline.averageMs / optimized.averageMs
                : 0.0;

        const double reduction =
            baseline.averageMs > 0
                ? (
                    1.0 -
                    optimized.averageMs / baseline.averageMs
                  ) * 100.0
                : 0.0;

        std::cout << "\nPerformance comparison\n";
        std::cout << std::string(45, '=') << "\n";

        std::cout << "Speedup: "
                  << speedup << "x\n";

        std::cout << "Execution-time reduction: "
                  << reduction << "%\n";

        std::cout << "Verified records: "
                  << optimizedData.size() << "\n";

        std::cout << "\nBenchmark completed successfully.\n";

        return 0;

    } catch (const std::exception& error) {
        std::cerr << "Benchmark error: "
                  << error.what() << "\n";

        return 1;
    }
}
