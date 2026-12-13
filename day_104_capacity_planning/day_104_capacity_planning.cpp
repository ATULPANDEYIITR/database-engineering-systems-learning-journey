#include <cmath>
#include <cstdlib>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

using namespace std;

struct CapacityInput {
    long double cpu;
    long double memory;
    long double storage;
    long double iops;
    long double growth;
    int years;
    long double utilization;
    long double headroom;
};

struct CapacityResult {
    string name;
    long double current;
    long double projected;
    long double required;
};

long double parseNumber(const char* value) {
    if (value == nullptr || *value == '\0') {
        throw invalid_argument("Empty numeric argument.");
    }

    char* end = nullptr;
    long double number = strtold(value, &end);

    if (end == value || *end != '\0' || !isfinite(number)) {
        throw invalid_argument("Invalid numeric argument: " + string(value));
    }

    return number;
}

void validate(const CapacityInput& input) {
    if (input.cpu <= 0 || input.memory <= 0 ||
        input.storage <= 0 || input.iops <= 0) {
        throw invalid_argument("Current capacity values must be positive.");
    }

    if (input.growth < 0 || input.growth > 5) {
        throw invalid_argument("Growth must be between 0 and 5.");
    }

    if (input.years < 0 || input.years > 30) {
        throw invalid_argument("Years must be between 0 and 30.");
    }

    if (input.utilization <= 0 || input.utilization > 1) {
        throw invalid_argument("Utilization must be greater than 0 and at most 1.");
    }

    if (input.headroom < 0 || input.headroom > 2) {
        throw invalid_argument("Headroom must be between 0 and 2.");
    }
}

vector<CapacityResult> calculateCapacity(const CapacityInput& input) {
    validate(input);

    const long double growthFactor =
        powl(1.0L + input.growth, input.years);

    const long double provisioningFactor =
        (1.0L + input.headroom) / input.utilization;

    if (!isfinite(growthFactor) || !isfinite(provisioningFactor)) {
        throw overflow_error("Growth calculation overflow.");
    }

    vector<pair<string, long double>> metrics = {
        {"CPU (vCPU)", input.cpu},
        {"Memory (GB)", input.memory},
        {"Storage (TB)", input.storage},
        {"IOPS", input.iops}
    };

    vector<CapacityResult> results;

    for (const auto& metric : metrics) {
        long double projected = metric.second * growthFactor;
        long double required = projected * provisioningFactor;

        if (!isfinite(projected) || !isfinite(required) ||
            required > static_cast<long double>(
                numeric_limits<unsigned long long>::max())) {
            throw overflow_error("Capacity overflow for " + metric.first);
        }

        results.push_back({
            metric.first,
            metric.second,
            projected,
            ceill(required)
        });
    }

    return results;
}

int main(int argc, char* argv[]) {
    try {
        CapacityInput input{
            16, 64, 10, 12000, 0.25L, 3, 0.70L, 0.20L
        };

        if (argc != 1 && argc != 9) {
            throw invalid_argument(
                "Usage: capacity_planner [CPU MEMORY_GB STORAGE_TB "
                "IOPS GROWTH YEARS UTILIZATION HEADROOM]"
            );
        }

        if (argc == 9) {
            input.cpu = parseNumber(argv[1]);
            input.memory = parseNumber(argv[2]);
            input.storage = parseNumber(argv[3]);
            input.iops = parseNumber(argv[4]);
            input.growth = parseNumber(argv[5]);

            long double years = parseNumber(argv[6]);

            if (floorl(years) != years ||
                years < 0 || years > 30) {
                throw invalid_argument(
                    "Years must be an integer between 0 and 30."
                );
            }

            input.years = static_cast<int>(years);
            input.utilization = parseNumber(argv[7]);
            input.headroom = parseNumber(argv[8]);
        }

        const auto results = calculateCapacity(input);

        cout << fixed << setprecision(2);
        cout << "\nINFRASTRUCTURE CAPACITY PLAN\n";
        cout << "============================\n";

        cout << "Planning years: " << input.years << '\n';
        cout << "Annual growth: "
             << input.growth * 100 << "%\n";
        cout << "Target utilization: "
             << input.utilization * 100 << "%\n";
        cout << "Headroom: "
             << input.headroom * 100 << "%\n";

        cout << "\n";
        cout << left << setw(20) << "RESOURCE"
             << right << setw(15) << "CURRENT"
             << setw(20) << "PROJECTED"
             << setw(20) << "REQUIRED" << '\n';

        cout << string(75, '-') << '\n';

        for (const auto& result : results) {
            cout << left << setw(20) << result.name
                 << right << setw(15) << result.current
                 << setw(20) << result.projected
                 << setw(20) << fixed << setprecision(0)
                 << result.required << '\n';

            cout << setprecision(2);
        }

        return 0;

    } catch (const exception& error) {
        cerr << "Error: " << error.what() << '\n';
        return 1;
    }
}
