#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <exception>
#include <iomanip>
#include <iostream>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

using Clock = std::chrono::steady_clock;

struct Config {
    double duration = 5.0;
    int concurrency = 10;
    int service_ms = 10;
};

struct Results {
    double elapsed = 0.0;
    std::size_t completed = 0;
    double throughput = 0.0;
    double average = 0.0;
    double minimum = 0.0;
    double maximum = 0.0;
    double p50 = 0.0;
    double p95 = 0.0;
    double p99 = 0.0;
    int max_concurrency = 0;
};

Config parse_arguments(int argc, char* argv[]) {
    Config config;

    for (int i = 1; i < argc; ++i) {
        std::string option = argv[i];

        if (i + 1 >= argc) {
            throw std::invalid_argument("Missing option value: " + option);
        }

        std::string value = argv[++i];

        try {
            std::size_t position = 0;

            if (option == "--duration") {
                config.duration = std::stod(value, &position);
            } else if (option == "--concurrency") {
                config.concurrency = std::stoi(value, &position);
            } else if (option == "--service-ms") {
                config.service_ms = std::stoi(value, &position);
            } else {
                throw std::invalid_argument("Unknown option: " + option);
            }

            if (position != value.size()) {
                throw std::invalid_argument("Invalid numeric argument.");
            }
        } catch (const std::exception&) {
            throw std::invalid_argument("Invalid value for " + option);
        }
    }

    if (!std::isfinite(config.duration) ||
        config.duration <= 0 || config.duration > 3600) {
        throw std::invalid_argument("Duration must be between 0 and 3600.");
    }

    if (config.concurrency < 1 || config.concurrency > 1000) {
        throw std::invalid_argument("Concurrency must be between 1 and 1000.");
    }

    if (config.service_ms < 1 || config.service_ms > 60000) {
        throw std::invalid_argument("Service time must be between 1 and 60000 ms.");
    }

    return config;
}

double percentile(const std::vector<double>& sorted, double p) {
    if (sorted.empty()) return 0.0;

    double position = (sorted.size() - 1) * p / 100.0;
    std::size_t lower = static_cast<std::size_t>(position);
    std::size_t upper = static_cast<std::size_t>(std::ceil(position));

    return sorted[lower] +
        (sorted[upper] - sorted[lower]) * (position - lower);
}

Results run_load_test(const Config& config) {
    const auto start = Clock::now();
    const auto deadline = start +
        std::chrono::duration_cast<Clock::duration>(
            std::chrono::duration<double>(config.duration)
        );

    std::atomic<int> active{0};
    std::atomic<int> max_active{0};
    std::atomic<std::size_t> completed{0};

    std::mutex latency_mutex;
    std::vector<double> latencies;

    auto worker = [&]() {
        while (Clock::now() < deadline) {
            auto request_start = Clock::now();

            int current = active.fetch_add(1) + 1;

            int observed = max_active.load();
            while (current > observed &&
                   !max_active.compare_exchange_weak(observed, current)) {
            }

            try {
                std::this_thread::sleep_for(
                    std::chrono::milliseconds(config.service_ms)
                );

                auto request_end = Clock::now();

                double latency =
                    std::chrono::duration<double, std::milli>(
                        request_end - request_start
                    ).count();

                {
                    std::lock_guard<std::mutex> lock(latency_mutex);
                    latencies.push_back(latency);
                }

                completed.fetch_add(1);
            } catch (...) {
                active.fetch_sub(1);
                throw;
            }

            active.fetch_sub(1);
        }
    };

    std::vector<std::thread> workers;
    workers.reserve(config.concurrency);

    try {
        for (int i = 0; i < config.concurrency; ++i) {
            workers.emplace_back(worker);
        }
    } catch (...) {
        for (auto& thread : workers) {
            if (thread.joinable()) thread.join();
        }
        throw;
    }

    for (auto& thread : workers) {
        thread.join();
    }

    auto end = Clock::now();

    double elapsed =
        std::chrono::duration<double>(end - start).count();

    if (latencies.empty()) {
        throw std::runtime_error("No requests completed.");
    }

    std::sort(latencies.begin(), latencies.end());

    double total = 0.0;

    for (double latency : latencies) {
        total += latency;
    }

    Results result;
    result.elapsed = elapsed;
    result.completed = completed.load();
    result.throughput = result.completed / elapsed;
    result.average = total / latencies.size();
    result.minimum = latencies.front();
    result.maximum = latencies.back();
    result.p50 = percentile(latencies, 50);
    result.p95 = percentile(latencies, 95);
    result.p99 = percentile(latencies, 99);
    result.max_concurrency = max_active.load();

    return result;
}

void print_report(const Results& r) {
    std::cout << std::fixed << std::setprecision(3);

    std::cout << "\n========== LOAD TEST REPORT ==========\n";
    std::cout << "Actual duration       : " << r.elapsed << " seconds\n";
    std::cout << "Completed requests    : " << r.completed << "\n";
    std::cout << "Throughput            : " << r.throughput << " requests/sec\n";
    std::cout << "Average latency       : " << r.average << " ms\n";
    std::cout << "Minimum latency       : " << r.minimum << " ms\n";
    std::cout << "Maximum latency       : " << r.maximum << " ms\n";
    std::cout << "P50 latency           : " << r.p50 << " ms\n";
    std::cout << "P95 latency           : " << r.p95 << " ms\n";
    std::cout << "P99 latency           : " << r.p99 << " ms\n";
    std::cout << "Maximum concurrency   : " << r.max_concurrency << "\n";
    std::cout << "======================================\n";
}

int main(int argc, char* argv[]) {
    try {
        Config config = parse_arguments(argc, argv);
        Results result = run_load_test(config);
        print_report(result);
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "Load test failed: " << error.what() << "\n";
        return 1;
    }
}
