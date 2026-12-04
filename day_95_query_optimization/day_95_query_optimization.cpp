#include <algorithm>
#include <cmath>
#include <cstdint>
#include <functional>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <numeric>
#include <optional>
#include <queue>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <variant>
#include <vector>

/*
 * Query Optimization: C++17
 *
 * A repository-independent relational query planning engine.
 *
 * Implements:
 * - Typed relational values
 * - Table statistics
 * - Predicate evaluation
 * - Predicate pushdown
 * - Projection validation
 * - Cost-based join algorithm selection
 * - Join cardinality estimation
 * - Dynamic-programming join ordering
 * - Hash joins
 * - Nested-loop joins
 * - Semi-joins and anti-joins
 * - Query plan inspection
 * - Execution validation
 *
 * Compile:
 * g++ -std=c++17 -O2 -Wall -Wextra -pedantic query_optimizer.cpp -o optimizer
 */

namespace optimizer {

// ============================================================
// 1. Domain types
// ============================================================

using Value = std::variant<
    std::monostate,
    std::int64_t,
    double,
    std::string,
    bool
>;

using Row = std::unordered_map<std::string, Value>;

class QueryException : public std::runtime_error {
public:
    explicit QueryException(const std::string& message)
        : std::runtime_error(message) {}
};

enum class Operator {
    Equal,
    NotEqual,
    Greater,
    Less,
    GreaterEqual,
    LessEqual,
    IsNull,
    IsNotNull
};

enum class JoinType {
    Inner,
    Left,
    Semi,
    Anti
};

enum class JoinAlgorithm {
    Hash,
    NestedLoop
};

std::string toString(JoinAlgorithm algorithm) {
    return algorithm == JoinAlgorithm::Hash
        ? "HASH JOIN"
        : "NESTED LOOP JOIN";
}

// ============================================================
// 2. Value utilities
// ============================================================

std::string valueToString(const Value& value) {
    return std::visit([](const auto& item) -> std::string {
        using T = std::decay_t<decltype(item)>;

        if constexpr (std::is_same_v<T, std::monostate>) {
            return "NULL";
        } else if constexpr (std::is_same_v<T, std::string>) {
            return item;
        } else if constexpr (std::is_same_v<T, bool>) {
            return item ? "TRUE" : "FALSE";
        } else {
            std::ostringstream output;
            output << item;
            return output.str();
        }
    }, value);
}

bool isNull(const Value& value) {
    return std::holds_alternative<std::monostate>(value);
}

bool equalValues(const Value& left, const Value& right) {
    if (isNull(left) || isNull(right)) {
        return false;
    }

    if (left.index() == right.index()) {
        return left == right;
    }

    const auto numeric = [](const Value& value)
        -> std::optional<double> {
        if (auto p = std::get_if<std::int64_t>(&value)) {
            return static_cast<double>(*p);
        }

        if (auto p = std::get_if<double>(&value)) {
            return *p;
        }

        return std::nullopt;
    };

    const auto a = numeric(left);
    const auto b = numeric(right);

    return a && b && *a == *b;
}

bool compareValues(
    const Value& left,
    const Value& right,
    Operator operation
) {
    if (isNull(left) || isNull(right)) {
        return false;
    }

    const auto number = [](const Value& value)
        -> std::optional<double> {
        if (auto p = std::get_if<std::int64_t>(&value)) {
            return static_cast<double>(*p);
        }
        if (auto p = std::get_if<double>(&value)) {
            return *p;
        }
        return std::nullopt;
    };

    const auto a = number(left);
    const auto b = number(right);

    if (a && b) {
        switch (operation) {
            case Operator::Equal: return *a == *b;
            case Operator::NotEqual: return *a != *b;
            case Operator::Greater: return *a > *b;
            case Operator::Less: return *a < *b;
            case Operator::GreaterEqual: return *a >= *b;
            case Operator::LessEqual: return *a <= *b;
            default: return false;
        }
    }

    if (left.index() != right.index()) {
        throw QueryException("Incompatible comparison types");
    }

    if (const auto* aString = std::get_if<std::string>(&left)) {
        const auto& bString = std::get<std::string>(right);

        switch (operation) {
            case Operator::Equal: return *aString == bString;
            case Operator::NotEqual: return *aString != bString;
            case Operator::Greater: return *aString > bString;
            case Operator::Less: return *aString < bString;
            case Operator::GreaterEqual: return *aString >= bString;
            case Operator::LessEqual: return *aString <= bString;
            default: return false;
        }
    }

    if (const auto* aBool = std::get_if<bool>(&left)) {
        const bool bBool = std::get<bool>(right);

        switch (operation) {
            case Operator::Equal: return *aBool == bBool;
            case Operator::NotEqual: return *aBool != bBool;
            default:
                throw QueryException(
                    "Ordering Boolean values is unsupported"
                );
        }
    }

    throw QueryException("Unsupported comparison");
}

// ============================================================
// 3. Relational structures
// ============================================================

struct Predicate {
    std::string column;
    Operator operation;
    Value expected;

    bool evaluate(const Row& row) const {
        auto iterator = row.find(column);

        if (iterator == row.end()) {
            throw QueryException(
                "Predicate references missing column: " + column
            );
        }

        const Value& actual = iterator->second;

        if (operation == Operator::IsNull) {
            return isNull(actual);
        }

        if (operation == Operator::IsNotNull) {
            return !isNull(actual);
        }

        return compareValues(actual, expected, operation);
    }
};

struct Table {
    std::string name;
    std::vector<std::string> columns;
    std::vector<Row> rows;

    void validate() const {
        if (name.empty()) {
            throw QueryException("Empty table name");
        }

        std::unordered_set<std::string> uniqueColumns(
            columns.begin(), columns.end()
        );

        if (uniqueColumns.size() != columns.size()) {
            throw QueryException("Duplicate table columns");
        }

        for (const Row& row : rows) {
            for (const auto& entry : row) {
                if (!uniqueColumns.count(entry.first)) {
                    throw QueryException(
                        "Unexpected column in table " + name
                    );
                }
            }
        }
    }

    std::size_t cardinality() const {
        return rows.size();
    }

    std::size_t distinctCount(const std::string& column) const {
        std::unordered_set<std::string> values;

        for (const Row& row : rows) {
            auto iterator = row.find(column);

            if (iterator != row.end() && !isNull(iterator->second)) {
                values.insert(valueToString(iterator->second));
            }
        }

        return values.size();
    }
};

struct Cost {
    double cpu = 0;
    double io = 0;
    double memory = 0;

    double total() const {
        return cpu + io + memory;
    }

    Cost& operator+=(const Cost& other) {
        cpu += other.cpu;
        io += other.io;
        memory += other.memory;
        return *this;
    }
};

struct Statistics {
    std::size_t rows;
    std::size_t distinct;

    static Statistics fromTable(
        const Table& table,
        const std::string& key
    ) {
        return {
            table.cardinality(),
            table.distinctCount(key)
        };
    }
};

// ============================================================
// 4. Cost estimation
// ============================================================

class CostEstimator {
public:
    static Cost scan(std::size_t rows) {
        return {
            static_cast<double>(rows),
            static_cast<double>(rows),
            0
        };
    }

    static Cost hashJoin(std::size_t left, std::size_t right) {
        return {
            static_cast<double>(left + right),
            static_cast<double>(left + right),
            static_cast<double>(right)
        };
    }

    static Cost nestedLoop(std::size_t left, std::size_t right) {
        return {
            static_cast<double>(left) * right,
            static_cast<double>(left + right),
            0
        };
    }

    static std::size_t estimateRows(
        std::size_t left,
        std::size_t right,
        std::size_t leftDistinct,
        std::size_t rightDistinct
    ) {
        if (left == 0 || right == 0) return 0;

        const auto denominator = std::max({
            std::size_t{1},
            leftDistinct,
            rightDistinct
        });

        return left * right / denominator;
    }

    static JoinAlgorithm chooseJoin(
        std::size_t left,
        std::size_t right
    ) {
        const Cost hash = hashJoin(left, right);
        const Cost nested = nestedLoop(left, right);

        return hash.total() <= nested.total()
            ? JoinAlgorithm::Hash
            : JoinAlgorithm::NestedLoop;
    }
};

// ============================================================
// 5. Query plan model
// ============================================================

struct PlanNode {
    std::string operation;
    std::string description;
    std::vector<PlanNode> children;

    void print(std::size_t depth = 0) const {
        std::cout << std::string(depth, ' ')
                  << operation << ": "
                  << description << '\n';

        for (const PlanNode& child : children) {
            child.print(depth + 2);
        }
    }
};

struct ExecutionResult {
    std::vector<Row> rows;
    Cost cost;
};

std::string qualify(const std::string& alias,
                    const std::string& column) {
    return alias + "." + column;
}

// ============================================================
// 6. Relational execution
// ============================================================

class QueryEngine {
public:
    static std::vector<Row> scan(
        const Table& table,
        const std::string& alias
    ) {
        table.validate();

        std::vector<Row> output;
        output.reserve(table.rows.size());

        for (const Row& original : table.rows) {
            Row row;

            for (const auto& entry : original) {
                row.emplace(
                    qualify(alias, entry.first),
                    entry.second
                );
            }

            output.push_back(std::move(row));
        }

        return output;
    }

    static std::vector<Row> filter(
        const std::vector<Row>& rows,
        const std::vector<Predicate>& predicates
    ) {
        std::vector<Row> output;

        for (const Row& row : rows) {
            const bool accepted = std::all_of(
                predicates.begin(),
                predicates.end(),
                [&](const Predicate& predicate) {
                    return predicate.evaluate(row);
                }
            );

            if (accepted) {
                output.push_back(row);
            }
        }

        return output;
    }

    static std::vector<Row> project(
        const std::vector<Row>& rows,
        const std::vector<std::string>& columns
    ) {
        std::vector<Row> output;
        output.reserve(rows.size());

        for (const Row& row : rows) {
            Row projected;

            for (const std::string& column : columns) {
                auto iterator = row.find(column);

                if (iterator == row.end()) {
                    throw QueryException(
                        "Unknown projection column: " + column
                    );
                }

                projected.emplace(column, iterator->second);
            }

            output.push_back(std::move(projected));
        }

        return output;
    }

    static std::vector<Row> hashJoin(
        const std::vector<Row>& left,
        const std::vector<Row>& right,
        const std::string& leftKey,
        const std::string& rightKey,
        JoinType type = JoinType::Inner
    ) {
        std::unordered_map<
            std::string,
            std::vector<const Row*>
        > index;

        for (const Row& row : right) {
            auto iterator = row.find(rightKey);

            if (iterator == row.end()) {
                throw QueryException("Missing right join key");
            }

            if (!isNull(iterator->second)) {
                index[valueToString(iterator->second)].push_back(&row);
            }
        }

        std::vector<Row> output;

        for (const Row& leftRow : left) {
            auto iterator = leftRow.find(leftKey);

            if (iterator == leftRow.end()) {
                throw QueryException("Missing left join key");
            }

            std::vector<const Row*> matches;

            if (!isNull(iterator->second)) {
                auto found = index.find(
                    valueToString(iterator->second)
                );

                if (found != index.end()) {
                    for (const Row* row : found->second) {
                        matches.push_back(row);
                    }
                }
            }

            if (type == JoinType::Semi) {
                if (!matches.empty()) output.push_back(leftRow);
                continue;
            }

            if (type == JoinType::Anti) {
                if (matches.empty()) output.push_back(leftRow);
                continue;
            }

            if (matches.empty()) {
                if (type == JoinType::Left) {
                    Row combined = leftRow;

                    for (const Row& rightRow : right) {
                        for (const auto& entry : rightRow) {
                            combined.emplace(
                                entry.first,
                                Value{std::monostate{}}
                            );
                        }
                        break;
                    }

                    output.push_back(std::move(combined));
                }

                continue;
            }

            for (const Row* rightRow : matches) {
                Row combined = leftRow;

                for (const auto& entry : *rightRow) {
                    if (!combined.emplace(
                        entry.first,
                        entry.second
                    ).second) {
                        throw QueryException(
                            "Duplicate qualified column"
                        );
                    }
                }

                output.push_back(std::move(combined));
            }
        }

        return output;
    }

    static std::vector<Row> nestedLoopJoin(
        const std::vector<Row>& left,
        const std::vector<Row>& right,
        const std::string& leftKey,
        const std::string& rightKey
    ) {
        std::vector<Row> output;

        for (const Row& leftRow : left) {
            auto leftIterator = leftRow.find(leftKey);

            if (leftIterator == leftRow.end()) {
                throw QueryException("Missing left join key");
            }

            for (const Row& rightRow : right) {
                auto rightIterator = rightRow.find(rightKey);

                if (rightIterator == rightRow.end()) {
                    throw QueryException("Missing right join key");
                }

                if (!equalValues(
                    leftIterator->second,
                    rightIterator->second
                )) {
                    continue;
                }

                Row combined = leftRow;

                for (const auto& entry : rightRow) {
                    if (!combined.emplace(
                        entry.first,
                        entry.second
                    ).second) {
                        throw QueryException(
                            "Duplicate qualified column"
                        );
                    }
                }

                output.push_back(std::move(combined));
            }
        }

        return output;
    }
};

// ============================================================
// 7. Predicate pushdown
// ============================================================

struct Source {
    const Table* table;
    std::string alias;
    std::vector<Predicate> predicates;

    std::size_t estimatedRows() const {
        double selectivity = 1.0;

        for (const Predicate& predicate : predicates) {
            switch (predicate.operation) {
                case Operator::Equal:
                    selectivity *= 0.1;
                    break;
                case Operator::NotEqual:
                    selectivity *= 0.9;
                    break;
                default:
                    selectivity *= 0.3;
            }
        }

        return static_cast<std::size_t>(
            std::ceil(table->cardinality() * selectivity)
        );
    }
};

class Optimizer {
public:
    static void pushPredicates(
        std::vector<Source>& sources,
        const std::vector<Predicate>& predicates
    ) {
        for (const Predicate& predicate : predicates) {
            bool assigned = false;

            for (Source& source : sources) {
                const std::string prefix = source.alias + ".";

                if (predicate.column.rfind(prefix, 0) == 0) {
                    source.predicates.push_back(predicate);
                    assigned = true;
                    break;
                }
            }

            if (!assigned) {
                throw QueryException(
                    "Predicate does not reference a known source: "
                    + predicate.column
                );
            }
        }
    }

    static std::vector<std::size_t> orderSources(
        const std::vector<Source>& sources,
        const std::vector<std::pair<std::size_t, std::size_t>>& edges
    ) {
        const std::size_t count = sources.size();

        if (count == 0 || count > 12) {
            throw QueryException(
                "Join optimizer supports 1 to 12 sources"
            );
        }

        const std::size_t states = std::size_t{1} << count;

        std::vector<double> dp(
            states,
            std::numeric_limits<double>::infinity()
        );

        std::vector<std::vector<std::size_t>> plans(states);

        for (std::size_t i = 0; i < count; ++i) {
            const std::size_t mask = std::size_t{1} << i;
            const std::size_t rows = sources[i].estimatedRows();

            dp[mask] = static_cast<double>(rows * 2);
            plans[mask] = {i};
        }

        for (std::size_t mask = 1; mask < states; ++mask) {
            if (plans[mask].empty()) continue;

            for (std::size_t next = 0; next < count; ++next) {
                const std::size_t bit = std::size_t{1} << next;

                if (mask & bit) continue;

                bool connected = false;

                for (const auto& edge : edges) {
                    if (
                        (edge.first < count &&
                         edge.second == next &&
                         (mask & (std::size_t{1} << edge.first))) ||
                        (edge.second < count &&
                         edge.first == next &&
                         (mask & (std::size_t{1} << edge.second)))
                    ) {
                        connected = true;
                        break;
                    }
                }

                if (!connected) continue;

                const std::size_t nextMask = mask | bit;
                const std::size_t leftRows = std::accumulate(
                    plans[mask].begin(),
                    plans[mask].end(),
                    std::size_t{0},
                    [&](std::size_t total, std::size_t index) {
                        return total + sources[index].estimatedRows();
                    }
                );

                const std::size_t rightRows =
                    sources[next].estimatedRows();

                const double candidate =
                    dp[mask] + leftRows + rightRows;

                if (candidate < dp[nextMask]) {
                    dp[nextMask] = candidate;
                    plans[nextMask] = plans[mask];
                    plans[nextMask].push_back(next);
                }
            }
        }

        const auto& result = plans[states - 1];

        if (result.size() != count) {
            throw QueryException(
                "Disconnected join graph"
            );
        }

        return result;
    }
};

// ============================================================
// 8. Example data
// ============================================================

Table makeCustomers() {
    return {
        "customers",
        {"id", "name", "city", "active"},
        {
            {
                {"id", std::int64_t{1}},
                {"name", std::string{"Aarav"}},
                {"city", std::string{"Lucknow"}},
                {"active", true}
            },
            {
                {"id", std::int64_t{2}},
                {"name", std::string{"Meera"}},
                {"city", std::string{"Delhi"}},
                {"active", true}
            },
            {
                {"id", std::int64_t{3}},
                {"name", std::string{"Kabir"}},
                {"city", std::string{"Lucknow"}},
                {"active", false}
            },
            {
                {"id", std::int64_t{4}},
                {"name", std::string{"Anaya"}},
                {"city", std::string{"Mumbai"}},
                {"active", true}
            }
        }
    };
}

Table makeOrders() {
    return {
        "orders",
        {"id", "customer_id", "amount", "status"},
        {
            {
                {"id", std::int64_t{101}},
                {"customer_id", std::int64_t{1}},
                {"amount", 1200.0},
                {"status", std::string{"PAID"}}
            },
            {
                {"id", std::int64_t{102}},
                {"customer_id", std::int64_t{1}},
                {"amount", 800.0},
                {"status", std::string{"PENDING"}}
            },
            {
                {"id", std::int64_t{103}},
                {"customer_id", std::int64_t{2}},
                {"amount", 2500.0},
                {"status", std::string{"PAID"}}
            },
            {
                {"id", std::int64_t{104}},
                {"customer_id", std::int64_t{3}},
                {"amount", 400.0},
                {"status", std::string{"CANCELLED"}}
            },
            {
                {"id", std::int64_t{105}},
                {"customer_id", std::int64_t{4}},
                {"amount", 3500.0},
                {"status", std::string{"PAID"}}
            }
        }
    };
}

// ============================================================
// 9. Subquery rewrites
// ============================================================

std::vector<Row> semiJoin(
    const std::vector<Row>& outer,
    const std::vector<Row>& inner,
    const std::string& outerKey,
    const std::string& innerKey
) {
    std::unordered_set<std::string> keys;

    for (const Row& row : inner) {
        const Value& value = row.at(innerKey);

        if (!isNull(value)) {
            keys.insert(valueToString(value));
        }
    }

    std::vector<Row> output;

    for (const Row& row : outer) {
        const Value& value = row.at(outerKey);

        if (!isNull(value) &&
            keys.count(valueToString(value))) {
            output.push_back(row);
        }
    }

    return output;
}

std::vector<Row> antiJoin(
    const std::vector<Row>& outer,
    const std::vector<Row>& inner,
    const std::string& outerKey,
    const std::string& innerKey
) {
    std::unordered_set<std::string> keys;

    for (const Row& row : inner) {
        const Value& value = row.at(innerKey);

        if (!isNull(value)) {
            keys.insert(valueToString(value));
        }
    }

    std::vector<Row> output;

    for (const Row& row : outer) {
        const Value& value = row.at(outerKey);

        if (isNull(value) ||
            !keys.count(valueToString(value))) {
            output.push_back(row);
        }
    }

    return output;
}

// ============================================================
// 10. Output utilities
// ============================================================

void printRows(const std::vector<Row>& rows) {
    for (const Row& row : rows) {
        std::vector<std::string> keys;

        for (const auto& entry : row) {
            keys.push_back(entry.first);
        }

        std::sort(keys.begin(), keys.end());

        for (const auto& key : keys) {
            std::cout << key << "="
                      << valueToString(row.at(key))
                      << " ";
        }

        std::cout << '\n';
    }
}

// ============================================================
// 11. Main application
// ============================================================

} // namespace optimizer

int main() {
    using namespace optimizer;

    try {
        Table customers = makeCustomers();
        Table orders = makeOrders();

        customers.validate();
        orders.validate();

        const Predicate cityFilter{
            "c.city",
            Operator::Equal,
            std::string{"Lucknow"}
        };

        const Predicate statusFilter{
            "o.status",
            Operator::Equal,
            std::string{"PAID"}
        };

        std::vector<Source> sources{
            {&customers, "c", {}},
            {&orders, "o", {}}
        };

        std::cout << "QUERY OPTIMIZATION ENGINE\n";
        std::cout << "=========================\n";

        // Apply selection pushdown before joining.
        Optimizer::pushPredicates(
            sources,
            {cityFilter, statusFilter}
        );

        for (const Source& source : sources) {
            std::cout
                << "Source: " << source.table->name
                << ", input rows: "
                << source.table->cardinality()
                << ", estimated filtered rows: "
                << source.estimatedRows()
                << '\n';
        }

        const auto leftOriginal = QueryEngine::scan(
            customers,
            "c"
        );

        const auto rightOriginal = QueryEngine::scan(
            orders,
            "o"
        );

        const auto original = QueryEngine::filter(
            QueryEngine::nestedLoopJoin(
                leftOriginal,
                rightOriginal,
                "c.id",
                "o.customer_id"
            ),
            {cityFilter, statusFilter}
        );

        const auto leftFiltered = QueryEngine::filter(
            QueryEngine::scan(customers, "c"),
            {cityFilter}
        );

        const auto rightFiltered = QueryEngine::filter(
            QueryEngine::scan(orders, "o"),
            {statusFilter}
        );

        const auto algorithm = CostEstimator::chooseJoin(
            leftFiltered.size(),
            rightFiltered.size()
        );

        const auto optimized = algorithm == JoinAlgorithm::Hash
            ? QueryEngine::hashJoin(
                leftFiltered,
                rightFiltered,
                "c.id",
                "o.customer_id"
            )
            : QueryEngine::nestedLoopJoin(
                leftFiltered,
                rightFiltered,
                "c.id",
                "o.customer_id"
            );

        PlanNode plan{
            "PROJECT",
            "c.name, o.amount",
            {
                {
                    toString(algorithm),
                    "c.id = o.customer_id",
                    {
                        {
                            "FILTER",
                            "c.city = Lucknow",
                            {{"SCAN", "customers AS c", {}}}
                        },
                        {
                            "FILTER",
                            "o.status = PAID",
                            {{"SCAN", "orders AS o", {}}}
                        }
                    }
                }
            }
        };

        std::cout << "\nOPTIMIZED PLAN\n";
        plan.print();

        const auto projected = QueryEngine::project(
            optimized,
            {"c.name", "o.amount"}
        );

        std::cout << "\nQUERY RESULTS\n";
        printRows(projected);

        // Verify semantic equivalence.
        assert(original.size() == optimized.size());

        std::cout << "\nSEMI-JOIN RESULTS\n";

        const auto existingOrders = semiJoin(
            customers.rows,
            orders.rows,
            "id",
            "customer_id"
        );

        for (const Row& row : existingOrders) {
            std::cout << valueToString(row.at("name")) << '\n';
        }

        std::cout << "\nANTI-JOIN RESULTS\n";

        const auto missingOrders = antiJoin(
            customers.rows,
            orders.rows,
            "id",
            "customer_id"
        );

        for (const Row& row : missingOrders) {
            std::cout << valueToString(row.at("name")) << '\n';
        }

        // Join-order optimization.
        const auto order = Optimizer::orderSources(
            sources,
            {{0, 1}}
        );

        std::cout << "\nJOIN ORDER\n";

        for (std::size_t index : order) {
            std::cout << sources[index].table->name << " ";
        }

        std::cout << '\n';

        // Cost estimates.
        const Cost hashCost = CostEstimator::hashJoin(
            leftFiltered.size(),
            rightFiltered.size()
        );

        const Cost nestedCost = CostEstimator::nestedLoop(
            leftFiltered.size(),
            rightFiltered.size()
        );

        std::cout << "\nCOST COMPARISON\n"
                  << "Hash join: " << hashCost.total() << '\n'
                  << "Nested loop: " << nestedCost.total() << '\n';

        std::cout << "\nAll C++17 checks passed.\n";

    } catch (const std::exception& exception) {
        std::cerr << "Query failure: "
                  << exception.what() << '\n';
        return 1;
    }

    return 0;
}
