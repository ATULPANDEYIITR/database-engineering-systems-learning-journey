#include <algorithm>
#include <cassert>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <map>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

/*
 * Table Partition Strategy
 *
 * C++17 partition routing and query optimization engine.
 *
 * Design:
 * - Monthly RANGE partitions
 * - Ordered partition catalog
 * - Event routing
 * - Interval-based partition pruning
 * - Retention-based partition removal
 * - Partition index metadata
 * - Merge-free reporting
 * - Input validation
 */

class PartitionException : public std::runtime_error {
public:
    explicit PartitionException(const std::string& message)
        : std::runtime_error(message) {}
};

struct Date {
    int year;
    int month;
    int day;

    bool operator<(const Date& other) const {
        if (year != other.year) return year < other.year;
        if (month != other.month) return month < other.month;
        return day < other.day;
    }

    bool operator==(const Date& other) const {
        return year == other.year &&
               month == other.month &&
               day == other.day;
    }

    bool operator>=(const Date& other) const {
        return !(*this < other);
    }

    bool operator<=(const Date& other) const {
        return *this < other || *this == other;
    }

    std::string str() const {
        std::ostringstream output;
        output << std::setfill('0')
               << std::setw(4) << year << "-"
               << std::setw(2) << month << "-"
               << std::setw(2) << day;
        return output.str();
    }

    void validate() const {
        static const int days[] = {
            31, 28, 31, 30, 31, 30,
            31, 31, 30, 31, 30, 31
        };

        if (year < 1 || month < 1 || month > 12) {
            throw PartitionException("Invalid year or month.");
        }

        int maximum = days[month - 1];

        bool leap = (year % 400 == 0) ||
                    (year % 4 == 0 && year % 100 != 0);

        if (month == 2 && leap) maximum = 29;

        if (day < 1 || day > maximum) {
            throw PartitionException("Invalid calendar day.");
        }
    }
};

Date firstDay(Date value) {
    value.validate();
    value.day = 1;
    return value;
}

Date nextMonth(Date value) {
    value = firstDay(value);

    if (value.month == 12) {
        return {value.year + 1, 1, 1};
    }

    return {value.year, value.month + 1, 1};
}

Date addMonths(Date value, int count) {
    value = firstDay(value);

    int total = value.year * 12 + value.month - 1 + count;

    if (total < 12) {
        throw PartitionException("Date arithmetic underflow.");
    }

    return {total / 12, total % 12 + 1, 1};
}

std::string partitionName(Date value) {
    value = firstDay(value);

    std::ostringstream output;
    output << "events_"
           << value.year << "_"
           << std::setfill('0') << std::setw(2)
           << value.month;

    return output.str();
}

struct Event {
    std::int64_t eventId;
    Date eventDate;
    std::int64_t customerId;
    double amount;
    std::string category;

    void validate() const {
        eventDate.validate();

        if (eventId <= 0 || customerId <= 0) {
            throw PartitionException(
                "Event and customer IDs must be positive."
            );
        }

        if (amount < 0) {
            throw PartitionException("Amount cannot be negative.");
        }

        if (category.empty()) {
            throw PartitionException("Category is required.");
        }
    }
};

struct Partition {
    std::string name;
    Date startDate;
    Date endDate;
    std::vector<Event> events;
    std::set<std::string> indexes;

    bool contains(const Date& value) const {
        return startDate <= value && value < endDate;
    }

    std::size_t size() const {
        return events.size();
    }

    std::size_t estimatedBytes() const {
        return events.size() * 128;
    }
};

struct QueryPlan {
    std::vector<std::string> scanned;
    std::vector<std::string> pruned;
    double pruningRatio = 0.0;
};

struct QueryResult {
    QueryPlan plan;
    std::vector<Event> rows;
    std::size_t examined = 0;
};

class PartitionManager {
private:
    std::map<std::string, Partition> partitions;
    std::set<std::int64_t> eventIds;
    int retentionMonths;

public:
    explicit PartitionManager(int retention = 12)
        : retentionMonths(retention) {
        if (retention < 1) {
            throw PartitionException(
                "Retention must be at least one month."
            );
        }
    }

    Partition& createPartition(Date start) {
        start = firstDay(start);

        std::string name = partitionName(start);

        auto existing = partitions.find(name);

        if (existing != partitions.end()) {
            return existing->second;
        }

        Partition partition;
        partition.name = name;
        partition.startDate = start;
        partition.endDate = nextMonth(start);

        auto result = partitions.emplace(name, std::move(partition));

        std::cout << "Created: " << name << '\n';

        return result.first->second;
    }

    std::vector<std::string> createRange(
        Date start,
        Date end
    ) {
        start.validate();
        end.validate();

        if (!(start < end)) {
            throw PartitionException("Invalid partition range.");
        }

        std::vector<std::string> created;

        Date current = firstDay(start);

        while (current < end) {
            created.push_back(createPartition(current).name);
            current = nextMonth(current);
        }

        return created;
    }

    Partition& findPartition(Date value) {
        value.validate();

        const std::string name = partitionName(value);
        auto iterator = partitions.find(name);

        if (iterator == partitions.end()) {
            throw PartitionException(
                "Missing partition for " + value.str()
            );
        }

        if (!iterator->second.contains(value)) {
            throw PartitionException("Partition boundary mismatch.");
        }

        return iterator->second;
    }

    void insert(const Event& event) {
        event.validate();

        if (eventIds.count(event.eventId)) {
            throw PartitionException("Duplicate event ID.");
        }

        Partition& partition = findPartition(event.eventDate);

        partition.events.push_back(event);
        eventIds.insert(event.eventId);
    }

    void insertBatch(const std::vector<Event>& events) {
        std::set<std::int64_t> batchIds;

        // Validate all records before inserting any record.
        for (const auto& event : events) {
            event.validate();

            if (eventIds.count(event.eventId) ||
                !batchIds.insert(event.eventId).second) {
                throw PartitionException(
                    "Duplicate event in batch."
                );
            }

            findPartition(event.eventDate);
        }

        for (const auto& event : events) {
            insert(event);
        }
    }

    void createIndex(const std::string& indexName) {
        if (indexName.empty()) {
            throw PartitionException("Index name is required.");
        }

        for (auto& [name, partition] : partitions) {
            partition.indexes.insert(indexName);
        }
    }

    QueryPlan plan(Date start, Date end) const {
        start.validate();
        end.validate();

        if (!(start < end)) {
            throw PartitionException("Invalid query interval.");
        }

        QueryPlan result;

        for (const auto& [name, partition] : partitions) {
            const bool overlaps =
                partition.startDate < end &&
                start < partition.endDate;

            if (overlaps) {
                result.scanned.push_back(name);
            } else {
                result.pruned.push_back(name);
            }
        }

        const std::size_t total = partitions.size();

        if (total > 0) {
            result.pruningRatio =
                static_cast<double>(result.pruned.size()) / total;
        }

        return result;
    }

    QueryResult query(
        Date start,
        Date end,
        const std::string& category = "",
        double minimumAmount = 0.0
    ) const {
        if (minimumAmount < 0) {
            throw PartitionException("Invalid minimum amount.");
        }

        QueryResult result;
        result.plan = plan(start, end);

        for (const auto& name : result.plan.scanned) {
            const Partition& partition = partitions.at(name);

            for (const auto& event : partition.events) {
                ++result.examined;

                if (!(start <= event.eventDate &&
                      event.eventDate < end)) {
                    continue;
                }

                if (!category.empty() &&
                    event.category != category) {
                    continue;
                }

                if (event.amount < minimumAmount) {
                    continue;
                }

                result.rows.push_back(event);
            }
        }

        std::sort(
            result.rows.begin(),
            result.rows.end(),
            [](const Event& a, const Event& b) {
                if (a.eventDate == b.eventDate) {
                    return a.eventId < b.eventId;
                }
                return a.eventDate < b.eventDate;
            }
        );

        return result;
    }

    std::vector<std::string> maintain(Date currentDate) {
        currentDate.validate();

        Date cutoff = addMonths(
            firstDay(currentDate),
            -(retentionMonths - 1)
        );

        std::vector<std::string> removed;

        for (auto iterator = partitions.begin();
             iterator != partitions.end();) {

            Partition& partition = iterator->second;

            if (partition.endDate <= cutoff) {
                for (const auto& event : partition.events) {
                    eventIds.erase(event.eventId);
                }

                removed.push_back(iterator->first);
                iterator = partitions.erase(iterator);
            } else {
                ++iterator;
            }
        }

        return removed;
    }

    void report() const {
        std::size_t totalRows = 0;
        std::size_t totalBytes = 0;

        std::cout << "\nPARTITION INVENTORY\n";

        for (const auto& [name, partition] : partitions) {
            totalRows += partition.size();
            totalBytes += partition.estimatedBytes();

            std::cout << name
                      << " | [" << partition.startDate.str()
                      << ", " << partition.endDate.str()
                      << ") | rows=" << partition.size()
                      << " | bytes=" << partition.estimatedBytes()
                      << '\n';
        }

        std::cout << "Partition count: " << partitions.size() << '\n';
        std::cout << "Total rows: " << totalRows << '\n';
        std::cout << "Estimated bytes: " << totalBytes << '\n';
    }

    std::size_t partitionCount() const {
        return partitions.size();
    }

    std::size_t totalRows() const {
        return eventIds.size();
    }
};

std::vector<Event> sampleEvents() {
    return {
        {1001, {2026, 1, 5}, 101, 1200, "SALES"},
        {1002, {2026, 1, 15}, 102, 800, "SUPPORT"},
        {1003, {2026, 2, 3}, 103, 2100, "SALES"},
        {1004, {2026, 2, 19}, 104, 500, "FINANCE"},
        {1005, {2026, 3, 8}, 105, 1500, "SALES"},
        {1006, {2026, 3, 21}, 106, 900, "SUPPORT"},
        {1007, {2026, 4, 11}, 107, 3000, "FINANCE"},
        {1008, {2026, 4, 25}, 108, 700, "SALES"},
        {1009, {2026, 5, 2}, 109, 1100, "SALES"},
        {1010, {2026, 5, 17}, 110, 400, "SUPPORT"},
        {1011, {2026, 6, 6}, 111, 1800, "FINANCE"},
        {1012, {2026, 6, 22}, 112, 950, "SALES"}
    };
}

void runTests(PartitionManager& manager) {
    assert(manager.partitionCount() == 6);
    assert(manager.totalRows() == 12);

    QueryPlan plan = manager.plan(
        {2026, 2, 1},
        {2026, 4, 1}
    );

    assert(plan.scanned.size() == 2);
    assert(plan.pruned.size() == 4);

    QueryResult result = manager.query(
        {2026, 1, 1},
        {2026, 3, 1},
        "SALES"
    );

    assert(result.rows.size() == 2);

    try {
        manager.insert({
            1001, {2026, 1, 5}, 101, 100, "SALES"
        });
        assert(false);
    } catch (const PartitionException&) {
        // Expected duplicate rejection.
    }

    try {
        manager.insert({
            2000, {2026, 7, 1}, 200, 100, "SALES"
        });
        assert(false);
    } catch (const PartitionException&) {
        // Expected missing partition rejection.
    }

    std::cout << "\nAll tests passed.\n";
}

int main() {
    try {
        PartitionManager manager(4);

        manager.createRange(
            {2026, 1, 1},
            {2026, 7, 1}
        );

        manager.createIndex("idx_customer_id");
        manager.createIndex("idx_category");

        manager.insertBatch(sampleEvents());

        std::cout << "\nQUERY PLAN\n";

        QueryResult result = manager.query(
            {2026, 2, 1},
            {2026, 5, 1}
        );

        std::cout << "Partitions scanned: ";

        for (const auto& name : result.plan.scanned) {
            std::cout << name << " ";
        }

        std::cout << "\nPartitions pruned: ";

        for (const auto& name : result.plan.pruned) {
            std::cout << name << " ";
        }

        std::cout << "\nPruning ratio: "
                  << std::fixed << std::setprecision(2)
                  << result.plan.pruningRatio * 100
                  << "%\n";

        std::cout << "Rows examined: "
                  << result.examined << '\n';

        std::cout << "Rows returned: "
                  << result.rows.size() << '\n';

        std::cout << "\nQUERY RESULTS\n";

        for (const auto& event : result.rows) {
            std::cout << event.eventId << " "
                      << event.eventDate.str() << " "
                      << event.category << " "
                      << event.amount << '\n';
        }

        runTests(manager);

        manager.report();

        std::cout << "\nRETENTION MAINTENANCE\n";

        const auto removed = manager.maintain(
            {2026, 7, 15}
        );

        for (const auto& name : removed) {
            std::cout << "Removed: " << name << '\n';
        }

        manager.report();

        return 0;

    } catch (const std::exception& error) {
        std::cerr << "Fatal error: "
                  << error.what() << '\n';
        return 1;
    }
}
