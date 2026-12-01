#include <algorithm>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <map>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>

/*
 * Reading PostgreSQL Query Execution Plans
 *
 * C++17 repository-independent plan analysis engine.
 *
 * Implements:
 * - Execution-tree domain modeling
 * - Scan and join identification
 * - Cardinality estimation evaluation
 * - Buffer and disk-spill diagnostics
 * - Nested-loop workload assessment
 * - Merge eligibility-style diagnostic aggregation
 * - Severity-based findings
 *
 * Input is represented using typed plan structures.
 * No external JSON dependency is required.
 */

enum class Severity {
    INFO,
    WARNING,
    CRITICAL
};

enum class NodeType {
    SEQUENTIAL_SCAN,
    INDEX_SCAN,
    INDEX_ONLY_SCAN,
    NESTED_LOOP,
    HASH_JOIN,
    MERGE_JOIN,
    HASH,
    SORT,
    AGGREGATE,
    OTHER
};

enum class SortStorage {
    NONE,
    MEMORY,
    DISK
};

std::string toString(Severity severity) {
    switch (severity) {
        case Severity::INFO: return "INFO";
        case Severity::WARNING: return "WARNING";
        case Severity::CRITICAL: return "CRITICAL";
    }
    return "UNKNOWN";
}

std::string toString(NodeType type) {
    switch (type) {
        case NodeType::SEQUENTIAL_SCAN: return "Seq Scan";
        case NodeType::INDEX_SCAN: return "Index Scan";
        case NodeType::INDEX_ONLY_SCAN: return "Index Only Scan";
        case NodeType::NESTED_LOOP: return "Nested Loop";
        case NodeType::HASH_JOIN: return "Hash Join";
        case NodeType::MERGE_JOIN: return "Merge Join";
        case NodeType::HASH: return "Hash";
        case NodeType::SORT: return "Sort";
        case NodeType::AGGREGATE: return "Aggregate";
        default: return "Other";
    }
}

struct ExecutionMetrics {
    double startupCost = 0.0;
    double totalCost = 0.0;
    double estimatedRows = 0.0;

    std::optional<double> actualRows;
    std::optional<double> loops;
    std::optional<double> executionTime;

    long long sharedHits = 0;
    long long sharedReads = 0;
    long long temporaryWrites = 0;

    SortStorage sortStorage = SortStorage::NONE;
};

struct PlanNode {
    NodeType type = NodeType::OTHER;
    std::string relation;
    std::string indexName;
    ExecutionMetrics metrics;
    std::vector<PlanNode> children;
};

struct Finding {
    Severity severity;
    std::string category;
    std::string message;
    std::string node;
    std::string relation;
};

struct AnalysisConfig {
    double cardinalityThreshold = 10.0;
    double nestedLoopThreshold = 10000.0;
    double largeScanThreshold = 1000.0;
};

class PlanValidationError : public std::runtime_error {
public:
    explicit PlanValidationError(const std::string& message)
        : std::runtime_error(message) {}
};

class PlanValidator {
public:
    static void validate(const PlanNode& root) {
        validateNode(root, 0);
    }

private:
    static void validateNode(const PlanNode& node, int depth) {
        if (depth > 200) {
            throw PlanValidationError("Maximum plan depth exceeded.");
        }

        const auto& m = node.metrics;

        if (
            !std::isfinite(m.startupCost) ||
            !std::isfinite(m.totalCost) ||
            !std::isfinite(m.estimatedRows) ||
            m.startupCost < 0 ||
            m.totalCost < 0 ||
            m.estimatedRows < 0
        ) {
            throw PlanValidationError("Invalid estimated metrics.");
        }

        if (m.actualRows.has_value()) {
            if (!std::isfinite(*m.actualRows) || *m.actualRows < 0) {
                throw PlanValidationError("Invalid actual row count.");
            }
        }

        if (m.loops.has_value()) {
            if (!std::isfinite(*m.loops) || *m.loops < 0) {
                throw PlanValidationError("Invalid loop count.");
            }
        }

        if (
            m.sharedHits < 0 ||
            m.sharedReads < 0 ||
            m.temporaryWrites < 0
        ) {
            throw PlanValidationError("Invalid buffer metrics.");
        }

        if (
            m.actualRows.has_value() &&
            !m.loops.has_value()
        ) {
            throw PlanValidationError(
                "Actual rows require an actual loop count."
            );
        }

        for (const auto& child : node.children) {
            validateNode(child, depth + 1);
        }
    }
};

class PlanAnalyzer {
private:
    AnalysisConfig config;
    std::vector<Finding> findings;

    void add(
        Severity severity,
        const std::string& category,
        const std::string& message,
        const PlanNode& node
    ) {
        findings.push_back({
            severity,
            category,
            message,
            toString(node.type),
            node.relation
        });
    }

    std::optional<double> cardinalityError(
        const ExecutionMetrics& metrics
    ) const {
        if (!metrics.actualRows.has_value()) {
            return std::nullopt;
        }

        const double estimated = metrics.estimatedRows;
        const double actual = *metrics.actualRows;

        if (estimated == 0 && actual == 0) return 1.0;

        if (estimated == 0 || actual == 0) {
            return std::numeric_limits<double>::infinity();
        }

        return std::max(
            estimated / actual,
            actual / estimated
        );
    }

    void analyzeScan(const PlanNode& node) {
        if (node.type == NodeType::SEQUENTIAL_SCAN) {
            const auto severity =
                node.metrics.estimatedRows > config.largeScanThreshold
                ? Severity::WARNING
                : Severity::INFO;

            add(
                severity,
                "SEQUENTIAL_SCAN",
                "Sequential scan detected. Evaluate selectivity, "
                "table size and index suitability.",
                node
            );
        }

        if (node.type == NodeType::INDEX_SCAN) {
            add(
                Severity::INFO,
                "INDEX_SCAN",
                "Index-based tuple retrieval detected.",
                node
            );
        }

        if (node.type == NodeType::INDEX_ONLY_SCAN) {
            add(
                Severity::INFO,
                "INDEX_ONLY_SCAN",
                "Index-only access detected. Heap visibility may "
                "still affect physical heap access.",
                node
            );
        }
    }

    void analyzeJoin(const PlanNode& node) {
        if (
            node.type == NodeType::HASH_JOIN ||
            node.type == NodeType::MERGE_JOIN
        ) {
            add(
                Severity::INFO,
                "JOIN_ALGORITHM",
                "Join algorithm: " + toString(node.type),
                node
            );
        }

        if (
            node.type != NodeType::NESTED_LOOP ||
            node.children.size() < 2
        ) {
            return;
        }

        const auto& outer = node.children[0].metrics;
        const auto& inner = node.children[1].metrics;

        if (
            !outer.actualRows.has_value() ||
            !inner.actualRows.has_value() ||
            !outer.loops.has_value() ||
            !inner.loops.has_value()
        ) {
            return;
        }

        const double outerRows =
            *outer.actualRows * *outer.loops;

        const double innerRows =
            *inner.actualRows * *inner.loops;

        const double work = outerRows * std::max(innerRows, 1.0);

        if (work >= config.nestedLoopThreshold) {
            add(
                Severity::WARNING,
                "NESTED_LOOP_WORKLOAD",
                "Potentially expensive nested-loop row combinations: "
                    + std::to_string(work),
                node
            );
        }
    }

    void analyzeNode(const PlanNode& node) {
        analyzeScan(node);
        analyzeJoin(node);

        const auto error = cardinalityError(node.metrics);

        if (
            error.has_value() &&
            *error >= config.cardinalityThreshold
        ) {
            add(
                Severity::CRITICAL,
                "CARDINALITY_MISMATCH",
                "Estimated and actual row counts differ by a factor of "
                    + std::to_string(*error)
                    + ". Check statistics and predicate selectivity.",
                node
            );
        }

        if (
            node.metrics.temporaryWrites > 0 ||
            node.metrics.sortStorage == SortStorage::DISK
        ) {
            add(
                Severity::WARNING,
                "DISK_SPILL",
                "Temporary disk activity detected. Investigate "
                "sort/hash memory requirements and work_mem.",
                node
            );
        }

        if (node.metrics.sharedReads > 0) {
            add(
                Severity::INFO,
                "PHYSICAL_READS",
                "Shared blocks read: "
                    + std::to_string(node.metrics.sharedReads),
                node
            );
        }

        if (node.type == NodeType::SORT) {
            add(
                Severity::INFO,
                "SORT_OPERATION",
                "Sort operation identified.",
                node
            );
        }
    }

public:
    explicit PlanAnalyzer(AnalysisConfig configuration = {})
        : config(configuration) {
        if (
            config.cardinalityThreshold <= 1 ||
            config.nestedLoopThreshold < 1 ||
            config.largeScanThreshold < 0
        ) {
            throw std::invalid_argument("Invalid analysis configuration.");
        }
    }

    const std::vector<Finding>& analyze(const PlanNode& root) {
        PlanValidator::validate(root);
        findings.clear();

        std::vector<const PlanNode*> stack = {&root};

        // Iterative traversal avoids recursive analysis stack growth.
        while (!stack.empty()) {
            const PlanNode* node = stack.back();
            stack.pop_back();

            analyzeNode(*node);

            for (auto it = node->children.rbegin();
                 it != node->children.rend();
                 ++it) {
                stack.push_back(&(*it));
            }
        }

        return findings;
    }

    void display(const PlanNode& root) const {
        std::cout << "\nPOSTGRESQL EXECUTION PLAN\n";
        std::cout << std::string(65, '=') << '\n';

        std::vector<std::pair<const PlanNode*, int>> stack = {
            {&root, 0}
        };

        while (!stack.empty()) {
            auto [node, depth] = stack.back();
            stack.pop_back();

            std::cout << std::string(depth * 2, ' ')
                      << toString(node->type);

            if (!node->relation.empty()) {
                std::cout << " [" << node->relation << "]";
            }

            std::cout << " | cost="
                      << node->metrics.totalCost
                      << " | estimated rows="
                      << node->metrics.estimatedRows;

            if (node->metrics.actualRows.has_value()) {
                std::cout << " | actual rows="
                          << *node->metrics.actualRows;
            }

            std::cout << '\n';

            for (auto it = node->children.rbegin();
                 it != node->children.rend();
                 ++it) {
                stack.push_back({&(*it), depth + 1});
            }
        }

        std::cout << "\nDIAGNOSTICS\n";
        std::cout << std::string(65, '-') << '\n';

        if (findings.empty()) {
            std::cout << "No findings.\n";
        }

        for (const auto& finding : findings) {
            std::cout << "[" << toString(finding.severity) << "] "
                      << finding.category << ": "
                      << finding.message << '\n';
        }
    }
};

PlanNode makeSamplePlan() {
    PlanNode root;

    root.type = NodeType::HASH_JOIN;
    root.metrics.startupCost = 100;
    root.metrics.totalCost = 850;
    root.metrics.estimatedRows = 5000;
    root.metrics.actualRows = 4800;
    root.metrics.loops = 1;
    root.metrics.executionTime = 18.5;

    PlanNode orders;
    orders.type = NodeType::SEQUENTIAL_SCAN;
    orders.relation = "orders";
    orders.metrics.totalCost = 500;
    orders.metrics.estimatedRows = 100000;
    orders.metrics.actualRows = 120000;
    orders.metrics.loops = 1;
    orders.metrics.sharedReads = 300;

    PlanNode hash;
    hash.type = NodeType::HASH;
    hash.metrics.totalCost = 80;
    hash.metrics.estimatedRows = 5000;
    hash.metrics.actualRows = 4800;
    hash.metrics.loops = 1;

    PlanNode customers;
    customers.type = NodeType::SEQUENTIAL_SCAN;
    customers.relation = "customers";
    customers.metrics.totalCost = 80;
    customers.metrics.estimatedRows = 5000;
    customers.metrics.actualRows = 4800;
    customers.metrics.loops = 1;

    hash.children.push_back(customers);

    root.children.push_back(orders);
    root.children.push_back(hash);

    return root;
}

void runTests() {
    PlanAnalyzer analyzer;
    PlanNode plan = makeSamplePlan();

    const auto& findings = analyzer.analyze(plan);

    if (findings.empty()) {
        throw std::runtime_error("Expected diagnostic findings.");
    }

    if (plan.type != NodeType::HASH_JOIN) {
        throw std::runtime_error("Root node validation failed.");
    }

    PlanNode invalid;
    invalid.metrics.totalCost = -1;

    try {
        analyzer.analyze(invalid);
        throw std::runtime_error("Invalid cost was accepted.");
    } catch (const PlanValidationError&) {
        // Expected validation failure.
    }

    PlanNode nested;
    nested.type = NodeType::NESTED_LOOP;

    PlanNode outer;
    outer.type = NodeType::INDEX_SCAN;
    outer.metrics.actualRows = 1000;
    outer.metrics.loops = 1;

    PlanNode inner;
    inner.type = NodeType::INDEX_SCAN;
    inner.metrics.actualRows = 100;
    inner.metrics.loops = 1;

    nested.children = {outer, inner};

    const auto& nestedFindings = analyzer.analyze(nested);

    const bool detected = std::any_of(
        nestedFindings.begin(),
        nestedFindings.end(),
        [](const Finding& finding) {
            return finding.category == "NESTED_LOOP_WORKLOAD";
        }
    );

    if (!detected) {
        throw std::runtime_error("Nested-loop workload not detected.");
    }

    std::cout << "All C++17 validation tests passed.\n";
}

int main(int argc, char* argv[]) {
    try {
        if (argc > 1 && std::string(argv[1]) == "--test") {
            runTests();
            return 0;
        }

        PlanNode plan = makeSamplePlan();

        AnalysisConfig config;
        config.cardinalityThreshold = 10;
        config.nestedLoopThreshold = 10000;

        PlanAnalyzer analyzer(config);

        analyzer.analyze(plan);
        analyzer.display(plan);

        return 0;
    } catch (const std::exception& error) {
        std::cerr << "Execution failed: "
                  << error.what() << '\n';
        return 1;
    }
}
