#include <algorithm>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <map>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>

using namespace std;

/*
 * EXPLAIN ANALYZE: Measuring Actual Query Execution
 *
 * C++17 repository-style execution-plan governance engine.
 * Evaluates estimated and actual query metrics, detects anomalies,
 * compares execution measurements, and produces diagnostic reports.
 */

enum class NodeType {
    SequentialScan,
    IndexScan,
    IndexOnlyScan,
    BitmapHeapScan,
    NestedLoop,
    HashJoin,
    MergeJoin,
    Sort,
    Aggregate,
    HashAggregate,
    Unknown
};

enum class Severity {
    Information,
    Warning,
    Critical
};

string nodeName(NodeType type) {
    switch (type) {
        case NodeType::SequentialScan: return "Seq Scan";
        case NodeType::IndexScan: return "Index Scan";
        case NodeType::IndexOnlyScan: return "Index Only Scan";
        case NodeType::BitmapHeapScan: return "Bitmap Heap Scan";
        case NodeType::NestedLoop: return "Nested Loop";
        case NodeType::HashJoin: return "Hash Join";
        case NodeType::MergeJoin: return "Merge Join";
        case NodeType::Sort: return "Sort";
        case NodeType::Aggregate: return "Aggregate";
        case NodeType::HashAggregate: return "HashAggregate";
        default: return "Unknown";
    }
}

struct BufferMetrics {
    long long sharedHits = 0;
    long long sharedReads = 0;
    long long sharedDirtied = 0;
    long long sharedWritten = 0;
    long long temporaryReads = 0;
    long long temporaryWrites = 0;

    long long totalSharedAccesses() const {
        return sharedHits + sharedReads +
               sharedDirtied + sharedWritten;
    }
};

struct PlanNode {
    NodeType type = NodeType::Unknown;
    string relation;
    string indexName;

    double startupCost = 0;
    double totalCost = 0;
    double estimatedRows = 0;

    double actualStartupTimeMs = 0;
    double actualTotalTimeMs = 0;
    double actualRows = 0;
    int loops = 0;

    BufferMetrics buffers;
    vector<PlanNode> children;

    void validate() const {
        if (startupCost < 0 || totalCost < 0 ||
            estimatedRows < 0 || actualStartupTimeMs < 0 ||
            actualTotalTimeMs < 0 || actualRows < 0 ||
            loops < 0) {
            throw invalid_argument("Negative execution-plan metric.");
        }

        if (startupCost > totalCost) {
            throw invalid_argument(
                "Startup cost cannot exceed total cost."
            );
        }

        if (buffers.sharedHits < 0 ||
            buffers.sharedReads < 0 ||
            buffers.temporaryWrites < 0) {
            throw invalid_argument("Invalid buffer metrics.");
        }

        for (const auto& child : children) {
            child.validate();
        }
    }

    double estimationRatio() const {
        if (estimatedRows == 0) {
            return actualRows == 0
                ? 1.0
                : numeric_limits<double>::infinity();
        }

        return actualRows / estimatedRows;
    }

    double totalObservedRows() const {
        return actualRows * loops;
    }

    double totalObservedTimeMs() const {
        return actualTotalTimeMs * loops;
    }
};

struct QueryExecution {
    string queryId;
    double planningTimeMs = 0;
    double executionTimeMs = 0;
    PlanNode root;

    void validate() const {
        if (queryId.empty()) {
            throw invalid_argument("Query identifier is required.");
        }

        if (planningTimeMs < 0 || executionTimeMs < 0) {
            throw invalid_argument("Invalid query timing.");
        }

        root.validate();
    }
};

struct Finding {
    Severity severity;
    string category;
    string message;
};

struct Policy {
    double maximumExecutionTimeMs = 100;
    double maximumEstimationRatio = 10;
    double largeSequentialScanRows = 10000;
    long long maximumTemporaryWrites = 0;
};

class GovernanceEngine {
private:
    Policy policy;

    void inspectNode(
        const PlanNode& node,
        vector<Finding>& findings
    ) const {
        const double ratio = node.estimationRatio();

        if (ratio >= policy.maximumEstimationRatio ||
            (ratio > 0 &&
             ratio <= 1.0 / policy.maximumEstimationRatio)) {
            findings.push_back({
                Severity::Warning,
                "CARDINALITY_ESTIMATION",
                nodeName(node.type) +
                ": estimated rows differ significantly from actual rows."
            });
        }

        if (node.type == NodeType::SequentialScan &&
            node.actualRows >= policy.largeSequentialScanRows) {
            findings.push_back({
                Severity::Warning,
                "SEQUENTIAL_SCAN",
                "Large sequential scan on " +
                (node.relation.empty() ? "unknown relation" : node.relation)
            });
        }

        if (node.buffers.temporaryWrites >
            policy.maximumTemporaryWrites) {
            findings.push_back({
                Severity::Warning,
                "TEMPORARY_IO",
                "Temporary blocks written: " +
                to_string(node.buffers.temporaryWrites)
            });
        }

        if (node.buffers.sharedReads > 0) {
            findings.push_back({
                Severity::Information,
                "STORAGE_READ",
                "Shared blocks read: " +
                to_string(node.buffers.sharedReads)
            });
        }

        for (const auto& child : node.children) {
            inspectNode(child, findings);
        }
    }

public:
    explicit GovernanceEngine(Policy configuredPolicy)
        : policy(configuredPolicy) {
        if (policy.maximumExecutionTimeMs < 0 ||
            policy.maximumEstimationRatio <= 1 ||
            policy.largeSequentialScanRows < 0) {
            throw invalid_argument("Invalid governance policy.");
        }
    }

    vector<Finding> evaluate(
        const QueryExecution& execution
    ) const {
        execution.validate();

        vector<Finding> findings;

        if (execution.executionTimeMs >
            policy.maximumExecutionTimeMs) {
            findings.push_back({
                Severity::Critical,
                "SLOW_QUERY",
                "Execution exceeded the configured time threshold."
            });
        }

        inspectNode(execution.root, findings);

        return findings;
    }

    void printNode(
        const PlanNode& node,
        int depth = 0
    ) const {
        string indentation(depth * 2, ' ');

        cout << indentation << "Node: "
             << nodeName(node.type) << '\n';

        cout << indentation << "Relation: "
             << (node.relation.empty() ? "N/A" : node.relation)
             << '\n';

        cout << indentation << "Index: "
             << (node.indexName.empty() ? "N/A" : node.indexName)
             << '\n';

        cout << indentation << "Estimated rows: "
             << node.estimatedRows << '\n';

        cout << indentation << "Actual rows: "
             << node.actualRows << '\n';

        cout << indentation << "Loops: "
             << node.loops << '\n';

        cout << indentation << "Actual time per loop: "
             << node.actualTotalTimeMs << " ms\n";

        cout << indentation << "Total observed time: "
             << node.totalObservedTimeMs() << " ms\n";

        cout << indentation << "Estimation ratio: "
             << node.estimationRatio() << '\n';

        cout << indentation << "Shared hits: "
             << node.buffers.sharedHits << '\n';

        cout << indentation << "Shared reads: "
             << node.buffers.sharedReads << '\n';

        cout << indentation << "Temporary writes: "
             << node.buffers.temporaryWrites << "\n\n";

        for (const auto& child : node.children) {
            printNode(child, depth + 1);
        }
    }

    void report(const QueryExecution& execution) const {
        execution.validate();

        cout << "\nQUERY: " << execution.queryId << '\n';
        cout << "Planning time: "
             << execution.planningTimeMs << " ms\n";
        cout << "Execution time: "
             << execution.executionTimeMs << " ms\n\n";

        cout << "EXECUTION TREE\n";
        printNode(execution.root);

        cout << "GOVERNANCE FINDINGS\n";

        const auto findings = evaluate(execution);

        if (findings.empty()) {
            cout << "No policy violations detected.\n";
            return;
        }

        for (const auto& finding : findings) {
            cout << "[" << finding.category << "] "
                 << finding.message << '\n';
        }
    }
};

class BenchmarkEngine {
public:
    struct Statistics {
        double minimum;
        double maximum;
        double mean;
        double median;
        double p95;
    };

    static Statistics calculate(vector<double> samples) {
        if (samples.empty()) {
            throw invalid_argument("Benchmark cannot be empty.");
        }

        for (double value : samples) {
            if (!isfinite(value) || value < 0) {
                throw invalid_argument("Invalid benchmark sample.");
            }
        }

        sort(samples.begin(), samples.end());

        const double sum = accumulate(
            samples.begin(), samples.end(), 0.0
        );

        const size_t middle = samples.size() / 2;

        const double median = samples.size() % 2
            ? samples[middle]
            : (samples[middle - 1] + samples[middle]) / 2.0;

        const size_t p95Index = static_cast<size_t>(
            ceil(0.95 * samples.size())
        ) - 1;

        return {
            samples.front(),
            samples.back(),
            sum / samples.size(),
            median,
            samples[p95Index]
        };
    }

    static double improvementPercent(
        const Statistics& before,
        const Statistics& after
    ) {
        if (before.median == 0) {
            return 0;
        }

        return (
            (before.median - after.median) /
            before.median
        ) * 100;
    }
};

PlanNode createSamplePlan() {
    PlanNode customers;
    customers.type = NodeType::SequentialScan;
    customers.relation = "customers";
    customers.startupCost = 0;
    customers.totalCost = 30;
    customers.estimatedRows = 1000;
    customers.actualStartupTimeMs = 0.02;
    customers.actualTotalTimeMs = 0.75;
    customers.actualRows = 1000;
    customers.loops = 1;
    customers.buffers.sharedHits = 25;

    PlanNode orders;
    orders.type = NodeType::IndexScan;
    orders.relation = "orders";
    orders.indexName = "idx_orders_customer";
    orders.startupCost = 0.42;
    orders.totalCost = 100;
    orders.estimatedRows = 100;
    orders.actualStartupTimeMs = 0.03;
    orders.actualTotalTimeMs = 2.4;
    orders.actualRows = 900;
    orders.loops = 1;
    orders.buffers.sharedHits = 40;
    orders.buffers.sharedReads = 5;

    PlanNode root;
    root.type = NodeType::HashJoin;
    root.startupCost = 15;
    root.totalCost = 180;
    root.estimatedRows = 500;
    root.actualStartupTimeMs = 0.5;
    root.actualTotalTimeMs = 3.2;
    root.actualRows = 900;
    root.loops = 1;
    root.buffers.sharedHits = 65;
    root.buffers.sharedReads = 5;
    root.children = {customers, orders};

    return root;
}

int main() {
    try {
        cout << fixed << setprecision(3);

        Policy policy;
        policy.maximumExecutionTimeMs = 100;
        policy.maximumEstimationRatio = 10;
        policy.largeSequentialScanRows = 10000;

        GovernanceEngine engine(policy);

        QueryExecution query{
            "customer_order_report",
            0.42,
            3.65,
            createSamplePlan()
        };

        engine.report(query);

        cout << "\nBENCHMARK COMPARISON\n";

        const auto before = BenchmarkEngine::calculate({
            18.2, 17.8, 19.1, 18.5, 18.0
        });

        const auto after = BenchmarkEngine::calculate({
            4.2, 4.0, 4.5, 4.1, 4.3
        });

        cout << "Before median: "
             << before.median << " ms\n";

        cout << "After median: "
             << after.median << " ms\n";

        cout << "Before P95: "
             << before.p95 << " ms\n";

        cout << "After P95: "
             << after.p95 << " ms\n";

        cout << "Median improvement: "
             << BenchmarkEngine::improvementPercent(
                    before, after
                )
             << "%\n";

        // Validation of the analytical engine.
        if (query.root.children.size() != 2 ||
            query.root.actualRows != 900 ||
            query.executionTimeMs <= 0) {
            throw runtime_error("Sample validation failed.");
        }

        cout << "\nValidation completed successfully.\n";

    } catch (const exception& error) {
        cerr << "Execution analysis error: "
             << error.what() << '\n';
        return 1;
    }

    return 0;
}
