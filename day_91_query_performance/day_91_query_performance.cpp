#include <algorithm>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <map>
#include <numeric>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>

using namespace std;

enum class Severity {
    LOW,
    MEDIUM,
    HIGH,
    CRITICAL
};

enum class Bottleneck {
    SLOW_EXECUTION,
    HIGH_FREQUENCY,
    HIGH_TOTAL_TIME,
    HIGH_VARIANCE,
    HIGH_CPU,
    HIGH_WAIT,
    HIGH_READS,
    LARGE_RESULT_SET
};

string toString(Severity severity) {
    switch (severity) {
        case Severity::LOW: return "LOW";
        case Severity::MEDIUM: return "MEDIUM";
        case Severity::HIGH: return "HIGH";
        case Severity::CRITICAL: return "CRITICAL";
    }
    return "UNKNOWN";
}

string toString(Bottleneck bottleneck) {
    switch (bottleneck) {
        case Bottleneck::SLOW_EXECUTION:
            return "SLOW_EXECUTION";
        case Bottleneck::HIGH_FREQUENCY:
            return "HIGH_FREQUENCY";
        case Bottleneck::HIGH_TOTAL_TIME:
            return "HIGH_TOTAL_TIME";
        case Bottleneck::HIGH_VARIANCE:
            return "HIGH_VARIANCE";
        case Bottleneck::HIGH_CPU:
            return "HIGH_CPU";
        case Bottleneck::HIGH_WAIT:
            return "HIGH_WAIT";
        case Bottleneck::HIGH_READS:
            return "HIGH_READS";
        case Bottleneck::LARGE_RESULT_SET:
            return "LARGE_RESULT_SET";
    }
    return "UNKNOWN";
}

struct QueryEvent {
    string id;
    string fingerprint;
    string sql;

    double durationMs = 0;
    double cpuMs = 0;
    double waitMs = 0;

    long long rowsReturned = 0;
    long long logicalReads = 0;
    long long physicalReads = 0;

    bool failed = false;
};

struct PerformancePolicy {
    double slowThresholdMs = 500;
    double criticalThresholdMs = 2000;
    double totalTimeThresholdMs = 10000;
    double varianceThresholdMs = 500;
    double cpuThresholdMs = 1000;
    double waitThresholdMs = 500;

    size_t frequencyThreshold = 100;
    long long readThreshold = 100000;
    long long resultThreshold = 10000;

    void validate() const {
        if (
            slowThresholdMs < 0 ||
            criticalThresholdMs < slowThresholdMs ||
            totalTimeThresholdMs < 0 ||
            varianceThresholdMs < 0 ||
            cpuThresholdMs < 0 ||
            waitThresholdMs < 0 ||
            readThreshold < 0 ||
            resultThreshold < 0 ||
            frequencyThreshold == 0
        ) {
            throw invalid_argument("Invalid performance policy");
        }
    }
};

struct QueryReport {
    string fingerprint;

    size_t executions = 0;

    double totalTimeMs = 0;
    double averageTimeMs = 0;
    double medianTimeMs = 0;
    double p95TimeMs = 0;
    double maximumTimeMs = 0;
    double standardDeviationMs = 0;

    double cpuMs = 0;
    double waitMs = 0;

    long long totalRows = 0;
    long long logicalReads = 0;
    long long physicalReads = 0;

    size_t errors = 0;

    Severity severity = Severity::LOW;
    set<Bottleneck> bottlenecks;
};

class QueryRepository {
private:
    map<string, vector<QueryEvent>> groups;
    vector<QueryEvent> events;

public:
    void record(const QueryEvent& event) {
        if (event.id.empty() || event.fingerprint.empty()) {
            throw invalid_argument("Query identifiers are required");
        }

        if (
            !isfinite(event.durationMs) ||
            !isfinite(event.cpuMs) ||
            !isfinite(event.waitMs) ||
            event.durationMs < 0 ||
            event.cpuMs < 0 ||
            event.waitMs < 0 ||
            event.rowsReturned < 0 ||
            event.logicalReads < 0 ||
            event.physicalReads < 0
        ) {
            throw invalid_argument("Invalid query telemetry");
        }

        events.push_back(event);
        groups[event.fingerprint].push_back(event);
    }

    const map<string, vector<QueryEvent>>& getGroups() const {
        return groups;
    }

    const vector<QueryEvent>& getEvents() const {
        return events;
    }
};

class PerformanceAnalyzer {
private:
    PerformancePolicy policy;

    static double percentile(
        vector<double> values,
        double fraction
    ) {
        if (values.empty()) return 0;

        sort(values.begin(), values.end());

        double position = fraction * (values.size() - 1);
        size_t lower = static_cast<size_t>(floor(position));
        size_t upper = static_cast<size_t>(ceil(position));

        if (lower == upper) return values[lower];

        double weight = position - lower;

        return values[lower] * (1 - weight)
            + values[upper] * weight;
    }

public:
    explicit PerformanceAnalyzer(PerformancePolicy p)
        : policy(p) {
        policy.validate();
    }

    QueryReport analyze(
        const string& fingerprint,
        const vector<QueryEvent>& events
    ) const {
        if (events.empty()) {
            throw invalid_argument("Cannot analyze empty query group");
        }

        QueryReport report;
        report.fingerprint = fingerprint;
        report.executions = events.size();

        vector<double> durations;

        for (const auto& event : events) {
            durations.push_back(event.durationMs);

            report.totalTimeMs += event.durationMs;
            report.cpuMs += event.cpuMs;
            report.waitMs += event.waitMs;

            report.totalRows += event.rowsReturned;
            report.logicalReads += event.logicalReads;
            report.physicalReads += event.physicalReads;

            report.errors += event.failed;
        }

        report.averageTimeMs =
            report.totalTimeMs / report.executions;

        report.medianTimeMs = percentile(durations, 0.50);
        report.p95TimeMs = percentile(durations, 0.95);

        report.maximumTimeMs =
            *max_element(durations.begin(), durations.end());

        double squaredError = 0;

        for (double duration : durations) {
            double difference =
                duration - report.averageTimeMs;

            squaredError += difference * difference;
        }

        report.standardDeviationMs = sqrt(
            squaredError / report.executions
        );

        if (report.maximumTimeMs >= policy.slowThresholdMs) {
            report.bottlenecks.insert(
                Bottleneck::SLOW_EXECUTION
            );
        }

        if (report.executions >= policy.frequencyThreshold) {
            report.bottlenecks.insert(
                Bottleneck::HIGH_FREQUENCY
            );
        }

        if (report.totalTimeMs >= policy.totalTimeThresholdMs) {
            report.bottlenecks.insert(
                Bottleneck::HIGH_TOTAL_TIME
            );
        }

        if (
            report.standardDeviationMs >=
            policy.varianceThresholdMs
        ) {
            report.bottlenecks.insert(
                Bottleneck::HIGH_VARIANCE
            );
        }

        if (report.cpuMs >= policy.cpuThresholdMs) {
            report.bottlenecks.insert(
                Bottleneck::HIGH_CPU
            );
        }

        if (report.waitMs >= policy.waitThresholdMs) {
            report.bottlenecks.insert(
                Bottleneck::HIGH_WAIT
            );
        }

        if (
            report.logicalReads >= policy.readThreshold ||
            report.physicalReads >= policy.readThreshold / 10
        ) {
            report.bottlenecks.insert(
                Bottleneck::HIGH_READS
            );
        }

        if (
            report.totalRows /
            static_cast<long long>(report.executions) >=
            policy.resultThreshold
        ) {
            report.bottlenecks.insert(
                Bottleneck::LARGE_RESULT_SET
            );
        }

        if (report.maximumTimeMs >= policy.criticalThresholdMs) {
            report.severity = Severity::CRITICAL;
        } else if (
            report.maximumTimeMs >= policy.slowThresholdMs ||
            report.totalTimeMs >= policy.totalTimeThresholdMs
        ) {
            report.severity = Severity::HIGH;
        } else if (!report.bottlenecks.empty()) {
            report.severity = Severity::MEDIUM;
        }

        return report;
    }

    vector<QueryReport> analyzeAll(
        const QueryRepository& repository
    ) const {
        vector<QueryReport> reports;

        for (const auto& [fingerprint, events] :
             repository.getGroups()) {
            reports.push_back(analyze(fingerprint, events));
        }

        sort(
            reports.begin(),
            reports.end(),
            [](const QueryReport& a, const QueryReport& b) {
                return a.totalTimeMs > b.totalTimeMs;
            }
        );

        return reports;
    }
};

class RecommendationEngine {
public:
    static vector<string> generate(
        const QueryReport& report,
        const string& sql
    ) {
        vector<string> recommendations;

        string normalized = sql;

        transform(
            normalized.begin(),
            normalized.end(),
            normalized.begin(),
            [](unsigned char c) {
                return static_cast<char>(tolower(c));
            }
        );

        if (normalized.find("select *") != string::npos) {
            recommendations.push_back(
                "Select only the required columns."
            );
        }

        if (normalized.find("join") != string::npos) {
            recommendations.push_back(
                "Inspect join cardinality and join-key indexes."
            );
        }

        if (normalized.find("order by") != string::npos) {
            recommendations.push_back(
                "Evaluate indexes supporting filtering and ordering."
            );
        }

        if (normalized.find("offset") != string::npos) {
            recommendations.push_back(
                "Evaluate keyset pagination for large offsets."
            );
        }

        if (
            report.bottlenecks.count(
                Bottleneck::HIGH_FREQUENCY
            )
        ) {
            recommendations.push_back(
                "Consider batching, caching, or reducing repeated calls."
            );
        }

        if (
            report.bottlenecks.count(
                Bottleneck::HIGH_VARIANCE
            )
        ) {
            recommendations.push_back(
                "Investigate parameter sensitivity and data skew."
            );
        }

        if (
            report.bottlenecks.count(
                Bottleneck::HIGH_WAIT
            )
        ) {
            recommendations.push_back(
                "Inspect database lock and I/O wait events."
            );
        }

        if (
            report.bottlenecks.count(
                Bottleneck::HIGH_READS
            )
        ) {
            recommendations.push_back(
                "Review execution plans for excessive page reads."
            );
        }

        if (
            report.bottlenecks.count(
                Bottleneck::LARGE_RESULT_SET
            )
        ) {
            recommendations.push_back(
                "Reduce result transfer using filters and pagination."
            );
        }

        if (recommendations.empty()) {
            recommendations.push_back(
                "Continue collecting telemetry and monitor thresholds."
            );
        }

        return recommendations;
    }
};

class MergeIndependentTelemetry {
public:
    static vector<QueryEvent> topSlow(
        const QueryRepository& repository,
        double threshold,
        size_t limit
    ) {
        vector<QueryEvent> result;

        for (const auto& event : repository.getEvents()) {
            if (event.durationMs >= threshold) {
                result.push_back(event);
            }
        }

        sort(
            result.begin(),
            result.end(),
            [](const QueryEvent& a, const QueryEvent& b) {
                return a.durationMs > b.durationMs;
            }
        );

        if (result.size() > limit) {
            result.resize(limit);
        }

        return result;
    }
};

void printReport(const QueryReport& report) {
    cout << "\nFingerprint: " << report.fingerprint << '\n';
    cout << "Severity: " << toString(report.severity) << '\n';
    cout << "Executions: " << report.executions << '\n';
    cout << "Total time: " << report.totalTimeMs << " ms\n";
    cout << "Average: " << report.averageTimeMs << " ms\n";
    cout << "Median: " << report.medianTimeMs << " ms\n";
    cout << "P95: " << report.p95TimeMs << " ms\n";
    cout << "Maximum: " << report.maximumTimeMs << " ms\n";
    cout << "Standard deviation: "
         << report.standardDeviationMs << " ms\n";

    cout << "Bottlenecks:\n";

    for (const auto& bottleneck : report.bottlenecks) {
        cout << "  - " << toString(bottleneck) << '\n';
    }
}

int main() {
    try {
        PerformancePolicy policy;
        policy.slowThresholdMs = 500;
        policy.criticalThresholdMs = 2000;
        policy.totalTimeThresholdMs = 10000;
        policy.frequencyThreshold = 100;

        QueryRepository repository;

        vector<QueryEvent> samples = {
            {
                "Q001", "FP_CUSTOMER",
                "SELECT * FROM orders WHERE customer_id = 10",
                650, 300, 100, 100, 15000, 500, false
            },
            {
                "Q002", "FP_CUSTOMER",
                "SELECT * FROM orders WHERE customer_id = 20",
                240, 120, 20, 100, 8000, 100, false
            },
            {
                "Q003", "FP_AGGREGATION",
                "SELECT SUM(amount) FROM orders GROUP BY status",
                2100, 1500, 400, 1000, 120000, 20000, false
            },
            {
                "Q004", "FP_AGGREGATION",
                "SELECT SUM(amount) FROM orders GROUP BY status",
                1700, 1200, 300, 1000, 110000, 18000, false
            },
            {
                "Q005", "FP_CUSTOMER",
                "SELECT * FROM orders WHERE customer_id = 30",
                120, 70, 10, 100, 5000, 50, false
            },
            {
                "Q006", "FP_REPORT",
                "SELECT * FROM orders ORDER BY created_at",
                2600, 1700, 600, 25000, 250000, 50000, true
            }
        };

        for (const auto& event : samples) {
            repository.record(event);
        }

        PerformanceAnalyzer analyzer(policy);

        auto reports = analyzer.analyzeAll(repository);

        cout << fixed << setprecision(2);
        cout << "QUERY PERFORMANCE GOVERNANCE ENGINE\n";
        cout << "====================================\n";

        for (const auto& report : reports) {
            printReport(report);

            const auto& events =
                repository.getGroups().at(report.fingerprint);

            auto recommendations =
                RecommendationEngine::generate(
                    report,
                    events.front().sql
                );

            cout << "Recommendations:\n";

            for (const auto& recommendation : recommendations) {
                cout << "  - " << recommendation << '\n';
            }
        }

        cout << "\nTOP SLOW EXECUTIONS\n";

        auto slowQueries = MergeIndependentTelemetry::topSlow(
            repository,
            policy.slowThresholdMs,
            5
        );

        for (const auto& event : slowQueries) {
            cout << event.id << " | "
                 << event.durationMs << " ms | "
                 << event.sql << '\n';
        }

        cout << "\nENGINE VALIDATION\n";

        try {
            QueryEvent invalid;
            invalid.id = "INVALID";
            invalid.fingerprint = "FP_INVALID";
            invalid.sql = "SELECT 1";
            invalid.durationMs = -10;

            repository.record(invalid);
        } catch (const invalid_argument& exception) {
            cout << "Invalid telemetry rejected: "
                 << exception.what() << '\n';
        }

        cout << "Analysis completed successfully.\n";

    } catch (const exception& exception) {
        cerr << "Performance engine error: "
             << exception.what() << '\n';

        return 1;
    }

    return 0;
}
