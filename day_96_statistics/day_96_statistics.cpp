#include <algorithm>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <map>
#include <numeric>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

using namespace std;

enum class HistogramStrategy {
    EquiWidth,
    EquiDepth
};

enum class AccessPath {
    SequentialScan,
    IndexScan
};

struct Bucket {
    double lower;
    double upper;
    size_t frequency;
};

struct ColumnStatistics {
    string columnName;
    size_t rowCount = 0;
    size_t nullCount = 0;
    size_t distinctCount = 0;

    optional<double> minimum;
    optional<double> maximum;

    vector<Bucket> histogram;
    map<double, size_t> mostCommonValues;

    size_t nonNullCount() const {
        return rowCount - nullCount;
    }

    double nullFraction() const {
        return rowCount == 0
            ? 0.0
            : static_cast<double>(nullCount) / rowCount;
    }

    void validate() const {
        if (nullCount > rowCount) {
            throw invalid_argument("Null count exceeds row count.");
        }

        if (distinctCount > nonNullCount()) {
            throw invalid_argument("Invalid distinct count.");
        }

        size_t total = 0;

        for (const auto& bucket : histogram) {
            if (bucket.lower > bucket.upper) {
                throw invalid_argument("Invalid histogram boundaries.");
            }
            total += bucket.frequency;
        }

        if (total != nonNullCount()) {
            throw invalid_argument("Histogram frequency mismatch.");
        }
    }
};

class HistogramBuilder {
public:
    static ColumnStatistics build(
        const string& name,
        const vector<optional<double>>& values,
        size_t bucketCount,
        HistogramStrategy strategy,
        size_t mcvLimit = 3
    ) {
        if (name.empty() || bucketCount == 0) {
            throw invalid_argument("Invalid histogram configuration.");
        }

        vector<double> valid;
        size_t nullCount = 0;

        for (const auto& value : values) {
            if (value.has_value()) {
                if (!isfinite(*value)) {
                    throw invalid_argument("Non-finite column value.");
                }
                valid.push_back(*value);
            } else {
                ++nullCount;
            }
        }

        sort(valid.begin(), valid.end());

        ColumnStatistics stats;
        stats.columnName = name;
        stats.rowCount = values.size();
        stats.nullCount = nullCount;

        set<double> distinct(valid.begin(), valid.end());
        stats.distinctCount = distinct.size();

        if (!valid.empty()) {
            stats.minimum = valid.front();
            stats.maximum = valid.back();
        }

        map<double, size_t> frequency;

        for (double value : valid) {
            ++frequency[value];
        }

        vector<pair<double, size_t>> ranked(
            frequency.begin(), frequency.end()
        );

        sort(
            ranked.begin(),
            ranked.end(),
            [](const auto& a, const auto& b) {
                if (a.second != b.second) {
                    return a.second > b.second;
                }
                return a.first < b.first;
            }
        );

        for (size_t i = 0; i < min(mcvLimit, ranked.size()); ++i) {
            stats.mostCommonValues[ranked[i].first] = ranked[i].second;
        }

        if (strategy == HistogramStrategy::EquiDepth) {
            buildEquiDepth(valid, bucketCount, stats);
        } else {
            buildEquiWidth(valid, bucketCount, stats);
        }

        stats.validate();
        return stats;
    }

private:
    static void buildEquiDepth(
        const vector<double>& values,
        size_t count,
        ColumnStatistics& stats
    ) {
        size_t n = values.size();

        for (size_t i = 0; i < count; ++i) {
            size_t start = i * n / count;
            size_t end = (i + 1) * n / count;

            if (start == end) continue;

            stats.histogram.push_back({
                values[start],
                values[end - 1],
                end - start
            });
        }
    }

    static void buildEquiWidth(
        const vector<double>& values,
        size_t count,
        ColumnStatistics& stats
    ) {
        if (values.empty()) return;

        double minimum = values.front();
        double maximum = values.back();

        if (minimum == maximum) {
            stats.histogram.push_back({
                minimum, maximum, values.size()
            });
            return;
        }

        double width = (maximum - minimum) / count;
        vector<size_t> frequencies(count, 0);

        for (double value : values) {
            size_t index = min(
                static_cast<size_t>((value - minimum) / width),
                count - 1
            );

            ++frequencies[index];
        }

        for (size_t i = 0; i < count; ++i) {
            if (frequencies[i] == 0) continue;

            stats.histogram.push_back({
                minimum + i * width,
                minimum + (i + 1) * width,
                frequencies[i]
            });
        }
    }
};

class CardinalityEstimator {
public:
    static double equality(
        const ColumnStatistics& stats,
        double value
    ) {
        if (stats.nonNullCount() == 0) return 0;

        auto found = stats.mostCommonValues.find(value);

        if (found != stats.mostCommonValues.end()) {
            return found->second;
        }

        size_t mcvRows = 0;

        for (const auto& entry : stats.mostCommonValues) {
            mcvRows += entry.second;
        }

        size_t remainingRows = stats.nonNullCount() - mcvRows;
        size_t remainingNDV = max(
            static_cast<size_t>(1),
            stats.distinctCount - stats.mostCommonValues.size()
        );

        return min(
            static_cast<double>(stats.rowCount),
            static_cast<double>(remainingRows) / remainingNDV
        );
    }

    static double equalitySelectivity(
        const ColumnStatistics& stats,
        double value
    ) {
        if (stats.rowCount == 0) return 0;

        return equality(stats, value) / stats.rowCount;
    }

    static double rangeSelectivity(
        const ColumnStatistics& stats,
        optional<double> lower,
        optional<double> upper
    ) {
        if (lower && upper && *lower > *upper) {
            throw invalid_argument("Invalid range.");
        }

        if (stats.rowCount == 0) return 0;

        double estimate = 0;

        for (const auto& bucket : stats.histogram) {
            if (lower && bucket.upper < *lower) continue;
            if (upper && bucket.lower > *upper) continue;

            if (bucket.lower == bucket.upper) {
                estimate += bucket.frequency;
                continue;
            }

            double lo = lower
                ? max(bucket.lower, *lower)
                : bucket.lower;

            double hi = upper
                ? min(bucket.upper, *upper)
                : bucket.upper;

            double fraction = max(
                0.0,
                min(
                    1.0,
                    (hi - lo) / (bucket.upper - bucket.lower)
                )
            );

            estimate += fraction * bucket.frequency;
        }

        return clamp(
            estimate / stats.rowCount,
            0.0,
            1.0
        );
    }

    static double join(
        size_t leftRows,
        size_t rightRows,
        size_t leftNDV,
        size_t rightNDV
    ) {
        if (leftNDV == 0 || rightNDV == 0) return 0;

        return static_cast<double>(leftRows) * rightRows /
            max(leftNDV, rightNDV);
    }

    static double qError(double estimated, double actual) {
        if (estimated < 0 || actual < 0) {
            throw invalid_argument("Negative cardinality.");
        }

        if (estimated == 0 && actual == 0) return 1;

        return max(estimated, actual) /
            max(1.0, min(estimated, actual));
    }
};

struct Relation {
    string name;
    size_t rowCount;
    unordered_map<string, ColumnStatistics> columns;
};

struct QueryPlan {
    AccessPath accessPath;
    double estimatedRows;
    double estimatedCost;
    double sequentialCost;
    double indexCost;
};

class GovernanceEngine {
private:
    double sequentialCostPerRow;
    double indexLookupCost;
    double indexTupleCost;

public:
    GovernanceEngine(
        double sequential = 1.0,
        double lookup = 3.0,
        double tuple = 4.0
    )
        : sequentialCostPerRow(sequential),
          indexLookupCost(lookup),
          indexTupleCost(tuple) {

        if (sequential < 0 || lookup < 0 || tuple < 0) {
            throw invalid_argument("Negative planner cost.");
        }
    }

    QueryPlan planEquality(
        const Relation& relation,
        const string& column,
        double value,
        bool indexAvailable
    ) const {

        auto found = relation.columns.find(column);

        if (found == relation.columns.end()) {
            throw invalid_argument("Unknown relation column.");
        }

        const auto& stats = found->second;

        double rows = CardinalityEstimator::equality(stats, value);

        double seq = relation.rowCount * sequentialCostPerRow;
        double index = indexLookupCost + rows * indexTupleCost;

        bool useIndex = indexAvailable && index < seq;

        return {
            useIndex ? AccessPath::IndexScan : AccessPath::SequentialScan,
            rows,
            useIndex ? index : seq,
            seq,
            index
        };
    }
};

class StatisticsLifecycle {
private:
    struct TableState {
        size_t rows = 0;
        size_t modifications = 0;
        size_t version = 1;
        size_t analyzedVersion = 1;
    };

    unordered_map<string, TableState> tables;
    size_t analyzeThreshold;

public:
    explicit StatisticsLifecycle(size_t threshold)
        : analyzeThreshold(threshold) {

        if (threshold == 0) {
            throw invalid_argument("ANALYZE threshold must be positive.");
        }
    }

    void registerTable(const string& name, size_t rows) {
        if (name.empty() || tables.count(name)) {
            throw invalid_argument("Invalid or duplicate table.");
        }

        tables[name] = {rows, 0, 1, 1};
    }

    void modify(const string& name, size_t count) {
        auto found = tables.find(name);

        if (found == tables.end() || count == 0) {
            throw invalid_argument("Invalid modification.");
        }

        auto& table = found->second;

        table.rows += count;
        table.modifications += count;
        ++table.version;
    }

    bool needsAnalyze(const string& name) const {
        auto found = tables.find(name);

        if (found == tables.end()) {
            throw invalid_argument("Unknown table.");
        }

        return found->second.modifications >= analyzeThreshold;
    }

    void analyze(const string& name) {
        auto found = tables.find(name);

        if (found == tables.end()) {
            throw invalid_argument("Unknown table.");
        }

        auto& table = found->second;

        table.analyzedVersion = table.version;
        table.modifications = 0;
    }

    bool isStale(const string& name) const {
        const auto& table = tables.at(name);
        return table.version != table.analyzedVersion;
    }
};

void printPlan(const QueryPlan& plan) {
    cout << "Access path: "
         << (plan.accessPath == AccessPath::IndexScan
             ? "INDEX SCAN"
             : "SEQUENTIAL SCAN")
         << '\n';

    cout << "Estimated rows: " << plan.estimatedRows << '\n';
    cout << "Estimated cost: " << plan.estimatedCost << '\n';
    cout << "Sequential alternative: " << plan.sequentialCost << '\n';
    cout << "Index alternative: " << plan.indexCost << '\n';
}

int main() {
    try {
        vector<optional<double>> values;

        for (int i = 0; i < 500; ++i) values.push_back(1.0);
        for (int i = 0; i < 200; ++i) values.push_back(2.0);
        for (int i = 0; i < 100; ++i) values.push_back(3.0);
        for (int i = 0; i < 200; ++i) {
            values.push_back(4.0 + (i % 30));
        }

        values.push_back(nullopt);
        values.push_back(nullopt);

        auto stats = HistogramBuilder::build(
            "customer_segment",
            values,
            8,
            HistogramStrategy::EquiDepth,
            3
        );

        cout << fixed << setprecision(4);

        cout << "COLUMN STATISTICS\n";
        cout << "Rows: " << stats.rowCount << '\n';
        cout << "Null fraction: " << stats.nullFraction() << '\n';
        cout << "Distinct count: " << stats.distinctCount << '\n';
        cout << "Minimum: " << *stats.minimum << '\n';
        cout << "Maximum: " << *stats.maximum << '\n';

        cout << "\nMOST COMMON VALUES\n";

        for (const auto& entry : stats.mostCommonValues) {
            cout << entry.first << " -> " << entry.second << '\n';
        }

        cout << "\nHISTOGRAM\n";

        for (const auto& bucket : stats.histogram) {
            cout << '[' << bucket.lower << ", "
                 << bucket.upper << "] frequency="
                 << bucket.frequency << '\n';
        }

        double estimated = CardinalityEstimator::equality(stats, 1.0);

        size_t actual = count_if(
            values.begin(),
            values.end(),
            [](const auto& value) {
                return value.has_value() && *value == 1.0;
            }
        );

        cout << "\nCARDINALITY ESTIMATION\n";
        cout << "Estimated: " << estimated << '\n';
        cout << "Actual: " << actual << '\n';
        cout << "Q-error: "
             << CardinalityEstimator::qError(estimated, actual)
             << '\n';

        double range = CardinalityEstimator::rangeSelectivity(
            stats, 2.0, 5.0
        );

        cout << "\nRANGE SELECTIVITY: " << range << '\n';

        Relation customers{
            "customers",
            stats.rowCount,
            {{"customer_segment", stats}}
        };

        GovernanceEngine engine;

        cout << "\nQUERY PLAN\n";

        printPlan(engine.planEquality(
            customers,
            "customer_segment",
            1.0,
            true
        ));

        cout << "\nJOIN CARDINALITY\n";

        cout << CardinalityEstimator::join(
            10000, 2000, 500, 100
        ) << '\n';

        cout << "\nSTATISTICS LIFECYCLE\n";

        StatisticsLifecycle lifecycle(100);

        lifecycle.registerTable("customers", 1000);
        lifecycle.modify("customers", 150);

        cout << "Needs ANALYZE: "
             << lifecycle.needsAnalyze("customers") << '\n';

        cout << "Stale: "
             << lifecycle.isStale("customers") << '\n';

        lifecycle.analyze("customers");

        cout << "After ANALYZE: "
             << lifecycle.isStale("customers") << '\n';

        // Verify empty and all-null column behavior.
        vector<optional<double>> empty;
        auto emptyStats = HistogramBuilder::build(
            "empty", empty, 5, HistogramStrategy::EquiDepth
        );

        if (CardinalityEstimator::equality(emptyStats, 10) != 0) {
            throw runtime_error("Empty-column test failed.");
        }

        vector<optional<double>> nullValues = {nullopt, nullopt};

        auto nullStats = HistogramBuilder::build(
            "nulls", nullValues, 3, HistogramStrategy::EquiDepth
        );

        if (nullStats.nullFraction() != 1.0) {
            throw runtime_error("Null-fraction test failed.");
        }

        if (CardinalityEstimator::qError(100, 100) != 1.0) {
            throw runtime_error("Q-error test failed.");
        }

        cout << "\nAll validation checks passed.\n";
    }
    catch (const exception& error) {
        cerr << "Execution error: " << error.what() << '\n';
        return 1;
    }

    return 0;
}
