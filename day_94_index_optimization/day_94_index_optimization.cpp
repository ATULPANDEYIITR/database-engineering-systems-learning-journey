#include <algorithm>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <map>
#include <numeric>
#include <set>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

using namespace std;

// ============================================================
// 1. DOMAIN MODEL
// ============================================================

enum class PredicateType {
    EQUALITY,
    RANGE
};

enum class IndexType {
    BTREE,
    HASH
};

enum class IndexState {
    ACTIVE,
    DISABLED,
    INVALID
};

string toString(PredicateType type) {
    return type == PredicateType::EQUALITY
        ? "EQUALITY"
        : "RANGE";
}

struct ColumnStats {
    string name;
    long long distinctValues;
    double nullFraction;

    ColumnStats(
        string name,
        long long distinctValues,
        double nullFraction = 0.0
    ) :
        name(move(name)),
        distinctValues(distinctValues),
        nullFraction(nullFraction)
    {
        if (this->distinctValues < 1) {
            throw invalid_argument(
                "Distinct values must be positive."
            );
        }

        if (
            this->nullFraction < 0 ||
            this->nullFraction > 1
        ) {
            throw invalid_argument(
                "Invalid null fraction."
            );
        }
    }

    double equalitySelectivity() const {
        return (1.0 - nullFraction) /
            static_cast<double>(distinctValues);
    }

    double rangeSelectivity(double fraction) const {
        if (fraction <= 0 || fraction > 1) {
            throw invalid_argument(
                "Range fraction must be in (0,1]."
            );
        }

        return fraction;
    }
};

struct Predicate {
    string column;
    PredicateType type;
    double rangeFraction = 0.10;
};

struct Query {
    string id;
    vector<Predicate> predicates;
    set<string> projection;
    vector<string> orderBy;
    int frequency = 1;
};

struct IndexDefinition {
    string name;
    vector<string> keys;
    vector<string> included;
    IndexType type = IndexType::BTREE;
    IndexState state = IndexState::ACTIVE;
    bool unique = false;
};

// ============================================================
// 2. TABLE CATALOG
// ============================================================

class TableCatalog {
private:
    string tableName;
    long long rowCount;

    unordered_map<string, ColumnStats> columns;

    vector<IndexDefinition> indexes;

public:
    TableCatalog(
        string name,
        long long rowCount
    ) :
        tableName(move(name)),
        rowCount(rowCount)
    {
        if (rowCount < 1) {
            throw invalid_argument(
                "Row count must be positive."
            );
        }
    }

    void addColumn(const ColumnStats& stats) {
        if (columns.count(stats.name)) {
            throw invalid_argument(
                "Duplicate column: " + stats.name
            );
        }

        columns.emplace(stats.name, stats);
    }

    void validateColumn(const string& column) const {
        if (!columns.count(column)) {
            throw invalid_argument(
                "Unknown column: " + column
            );
        }
    }

    const ColumnStats& getStats(
        const string& column
    ) const {
        validateColumn(column);
        return columns.at(column);
    }

    void addIndex(const IndexDefinition& index) {
        if (index.name.empty() || index.keys.empty()) {
            throw invalid_argument(
                "Index name and keys are required."
            );
        }

        for (const auto& existing : indexes) {
            if (existing.name == index.name) {
                throw invalid_argument(
                    "Duplicate index name."
                );
            }
        }

        set<string> uniqueColumns;

        for (const string& column : index.keys) {
            validateColumn(column);

            if (!uniqueColumns.insert(column).second) {
                throw invalid_argument(
                    "Duplicate index key."
                );
            }
        }

        for (const string& column : index.included) {
            validateColumn(column);

            if (!uniqueColumns.insert(column).second) {
                throw invalid_argument(
                    "Included column duplicates an index key."
                );
            }
        }

        indexes.push_back(index);
    }

    const vector<IndexDefinition>& getIndexes() const {
        return indexes;
    }

    long long getRowCount() const {
        return rowCount;
    }

    const string& getName() const {
        return tableName;
    }
};

// ============================================================
// 3. SELECTIVITY ESTIMATION
// ============================================================

class SelectivityEstimator {
public:
    static double estimate(
        const TableCatalog& table,
        const Query& query
    ) {
        double result = 1.0;

        for (const Predicate& predicate : query.predicates) {
            const ColumnStats& stats =
                table.getStats(predicate.column);

            if (predicate.type == PredicateType::EQUALITY) {
                result *= stats.equalitySelectivity();
            } else {
                result *= stats.rangeSelectivity(
                    predicate.rangeFraction
                );
            }
        }

        return clamp(result, 0.0, 1.0);
    }

    static double estimatedRows(
        const TableCatalog& table,
        const Query& query
    ) {
        return table.getRowCount() *
            estimate(table, query);
    }
};

// ============================================================
// 4. INDEX EVALUATION RESULT
// ============================================================

struct Evaluation {
    string indexName;
    bool usable = false;
    bool covering = false;
    bool orderCovered = false;

    vector<string> matchedKeys;

    double selectivity = 1.0;
    double estimatedRows = 0;
    double estimatedCost = 0;
    double tableScanCost = 0;
    double score = 0;
};

// ============================================================
// 5. GOVERNANCE AND OPTIMIZATION ENGINE
// ============================================================

class IndexGovernanceEngine {
private:
    const TableCatalog& table;

    static vector<string> getEqualityColumns(
        const Query& query
    ) {
        vector<string> result;

        for (const auto& predicate : query.predicates) {
            if (predicate.type == PredicateType::EQUALITY) {
                result.push_back(predicate.column);
            }
        }

        return result;
    }

public:
    explicit IndexGovernanceEngine(
        const TableCatalog& table
    ) : table(table) {}

    void validateQuery(const Query& query) const {
        if (query.frequency < 1) {
            throw invalid_argument(
                "Query frequency must be positive."
            );
        }

        for (const auto& predicate : query.predicates) {
            table.validateColumn(predicate.column);
        }

        for (const auto& column : query.projection) {
            table.validateColumn(column);
        }

        for (const auto& column : query.orderBy) {
            table.validateColumn(column);
        }
    }

    Evaluation evaluate(
        const Query& query,
        const IndexDefinition& index
    ) const {
        validateQuery(query);

        Evaluation result;
        result.indexName = index.name;

        if (index.state != IndexState::ACTIVE) {
            return result;
        }

        unordered_map<string, Predicate> predicates;

        for (const auto& predicate : query.predicates) {
            predicates.emplace(
                predicate.column,
                predicate
            );
        }

        // B-tree indexes require a usable leading prefix.
        for (const string& key : index.keys) {
            auto found = predicates.find(key);

            if (found == predicates.end()) {
                break;
            }

            const Predicate& predicate = found->second;

            const ColumnStats& stats =
                table.getStats(key);

            if (predicate.type == PredicateType::EQUALITY) {
                result.selectivity *=
                    stats.equalitySelectivity();
            } else {
                result.selectivity *=
                    stats.rangeSelectivity(
                        predicate.rangeFraction
                    );
            }

            result.matchedKeys.push_back(key);

            // A range condition terminates the
            // contiguous search-key prefix.
            if (predicate.type == PredicateType::RANGE) {
                break;
            }
        }

        if (result.matchedKeys.empty()) {
            return result;
        }

        result.usable = true;

        result.estimatedRows =
            table.getRowCount() * result.selectivity;

        set<string> available;

        available.insert(
            index.keys.begin(),
            index.keys.end()
        );

        available.insert(
            index.included.begin(),
            index.included.end()
        );

        result.covering = all_of(
            query.projection.begin(),
            query.projection.end(),
            [&](const string& column) {
                return available.count(column) > 0;
            }
        );

        // Verify requested ordering against the
        // remaining index key sequence.
        if (query.orderBy.empty()) {
            result.orderCovered = true;
        } else {
            size_t start = result.matchedKeys.size();

            result.orderCovered =
                start + query.orderBy.size() <=
                index.keys.size();

            if (result.orderCovered) {
                for (
                    size_t i = 0;
                    i < query.orderBy.size();
                    ++i
                ) {
                    if (
                        index.keys[start + i] !=
                        query.orderBy[i]
                    ) {
                        result.orderCovered = false;
                        break;
                    }
                }
            }
        }

        result.tableScanCost =
            static_cast<double>(table.getRowCount());

        result.estimatedCost =
            log2(
                static_cast<double>(
                    table.getRowCount() + 1
                )
            ) +
            result.estimatedRows *
            (result.covering ? 0.15 : 1.0);

        if (!result.covering) {
            result.estimatedCost +=
                result.estimatedRows * 0.25;
        }

        if (!result.orderCovered) {
            result.estimatedCost +=
                result.estimatedRows *
                log2(max(2.0, result.estimatedRows));
        }

        result.score = clamp(
            (
                1.0 -
                result.estimatedCost /
                result.tableScanCost
            ) * 100.0,
            0.0,
            100.0
        );

        return result;
    }

    vector<Evaluation> recommend(
        const Query& query
    ) const {
        vector<Evaluation> results;

        for (const auto& index : table.getIndexes()) {
            results.push_back(
                evaluate(query, index)
            );
        }

        sort(
            results.begin(),
            results.end(),
            [](const Evaluation& a, const Evaluation& b) {
                if (a.usable != b.usable) {
                    return a.usable > b.usable;
                }

                return a.score > b.score;
            }
        );

        return results;
    }

    IndexDefinition suggestIndex(
        const Query& query
    ) const {
        validateQuery(query);

        vector<string> keys;
        vector<string> included;

        for (const auto& predicate : query.predicates) {
            if (predicate.type == PredicateType::EQUALITY) {
                keys.push_back(predicate.column);
            }
        }

        for (const auto& predicate : query.predicates) {
            if (predicate.type == PredicateType::RANGE) {
                keys.push_back(predicate.column);
            }
        }

        if (keys.empty()) {
            throw invalid_argument(
                "No indexable predicates."
            );
        }

        sort(keys.begin(), keys.end());
        keys.erase(
            unique(keys.begin(), keys.end()),
            keys.end()
        );

        for (const string& column : query.projection) {
            if (
                find(keys.begin(), keys.end(), column)
                == keys.end()
            ) {
                included.push_back(column);
            }
        }

        return {
            "idx_suggested_" + query.id,
            keys,
            included,
            IndexType::BTREE,
            IndexState::ACTIVE,
            false
        };
    }
};

// ============================================================
// 6. WORKLOAD ANALYSIS
// ============================================================

struct WorkloadMetric {
    string queryId;
    double selectivity;
    double estimatedRows;
    string recommendedIndex;
    double score;
};

class WorkloadAnalyzer {
private:
    const IndexGovernanceEngine& engine;
    const TableCatalog& table;

public:
    WorkloadAnalyzer(
        const IndexGovernanceEngine& engine,
        const TableCatalog& table
    ) :
        engine(engine),
        table(table)
    {}

    vector<WorkloadMetric> analyze(
        const vector<Query>& workload
    ) const {
        vector<WorkloadMetric> metrics;

        for (const Query& query : workload) {
            auto evaluations = engine.recommend(query);

            auto best = find_if(
                evaluations.begin(),
                evaluations.end(),
                [](const Evaluation& evaluation) {
                    return evaluation.usable;
                }
            );

            metrics.push_back({
                query.id,
                SelectivityEstimator::estimate(
                    table, query
                ),
                SelectivityEstimator::estimatedRows(
                    table, query
                ),
                best == evaluations.end()
                    ? "TABLE SCAN"
                    : best->indexName,
                best == evaluations.end()
                    ? 0.0
                    : best->score
            });
        }

        return metrics;
    }
};

// ============================================================
// 7. EXECUTABLE APPLICATION
// ============================================================

int main() {
    try {
        TableCatalog orders("orders", 1000000);

        orders.addColumn({
            "order_id", 1000000
        });

        orders.addColumn({
            "tenant_id", 500
        });

        orders.addColumn({
            "customer_id", 100000
        });

        orders.addColumn({
            "status", 5
        });

        orders.addColumn({
            "created_at", 3650
        });

        orders.addColumn({
            "total_amount", 50000
        });

        orders.addIndex({
            "idx_tenant_status_date",
            {"tenant_id", "status", "created_at"},
            {"customer_id", "total_amount"},
            IndexType::BTREE,
            IndexState::ACTIVE,
            false
        });

        orders.addIndex({
            "idx_customer",
            {"customer_id"},
            {},
            IndexType::BTREE,
            IndexState::ACTIVE,
            false
        });

        orders.addIndex({
            "idx_status",
            {"status"},
            {},
            IndexType::BTREE,
            IndexState::ACTIVE,
            false
        });

        Query query1{
            "Q1",
            {
                {"tenant_id", PredicateType::EQUALITY},
                {"status", PredicateType::EQUALITY},
                {"created_at", PredicateType::RANGE, 0.05}
            },
            {"customer_id", "total_amount", "created_at"},
            {"created_at"},
            500
        };

        Query query2{
            "Q2",
            {
                {"customer_id", PredicateType::EQUALITY}
            },
            {"order_id", "total_amount"},
            {},
            100
        };

        Query query3{
            "Q3",
            {
                {"created_at", PredicateType::RANGE, 0.01}
            },
            {"order_id", "total_amount"},
            {},
            50
        };

        IndexGovernanceEngine engine(orders);

        vector<Query> workload = {
            query1,
            query2,
            query3
        };

        cout << fixed << setprecision(4);

        cout << "\nINDEX GOVERNANCE ENGINE\n";
        cout << string(65, '=') << "\n";

        for (const Query& query : workload) {
            cout << "\nQuery: " << query.id << "\n";

            cout << "Selectivity: "
                 << SelectivityEstimator::estimate(
                     orders, query
                 ) << "\n";

            cout << "Estimated rows: "
                 << SelectivityEstimator::estimatedRows(
                     orders, query
                 ) << "\n";

            for (const Evaluation& evaluation :
                 engine.recommend(query)) {

                cout << "Index: "
                     << evaluation.indexName
                     << " | usable: "
                     << boolalpha
                     << evaluation.usable
                     << " | covering: "
                     << evaluation.covering
                     << " | score: "
                     << evaluation.score
                     << "\n";
            }
        }

        // Workload-level evaluation.
        WorkloadAnalyzer analyzer(engine, orders);

        cout << "\nWORKLOAD REPORT\n";

        for (const auto& metric :
             analyzer.analyze(workload)) {

            cout << metric.queryId
                 << " | Selectivity: "
                 << metric.selectivity
                 << " | Rows: "
                 << metric.estimatedRows
                 << " | Index: "
                 << metric.recommendedIndex
                 << " | Score: "
                 << metric.score
                 << "\n";
        }

        // Composite index suggestion.
        auto suggestion = engine.suggestIndex(query1);

        cout << "\nSUGGESTED INDEX\n";
        cout << suggestion.name << "\n";

        cout << "Keys: ";

        for (const auto& column : suggestion.keys) {
            cout << column << " ";
        }

        cout << "\nIncluded: ";

        for (const auto& column : suggestion.included) {
            cout << column << " ";
        }

        cout << "\n";

        // Invalid query test.
        try {
            Query invalidQuery{
                "INVALID",
                {
                    {"unknown_column", PredicateType::EQUALITY}
                },
                {"order_id"},
                {},
                1
            };

            engine.recommend(invalidQuery);

            throw runtime_error(
                "Validation failed to reject unknown column."
            );
        } catch (const invalid_argument& error) {
            cout << "\nExpected validation failure: "
                 << error.what() << "\n";
        }

        // Verify selectivity boundaries.
        Query unrestricted{
            "Q4",
            {},
            {"order_id"},
            {},
            1
        };

        if (
            SelectivityEstimator::estimate(
                orders, unrestricted
            ) != 1.0
        ) {
            throw runtime_error(
                "Unrestricted query selectivity is incorrect."
            );
        }

        cout << "\nAll tests passed.\n";

    } catch (const exception& error) {
        cerr << "ERROR: " << error.what() << "\n";
        return 1;
    }

    return 0;
}
