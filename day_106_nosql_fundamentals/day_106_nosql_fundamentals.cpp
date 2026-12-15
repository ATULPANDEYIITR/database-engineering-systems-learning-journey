#include <iostream>
#include <string>
#include <vector>
#include <map>
#include <variant>
#include <stdexcept>
#include <algorithm>
#include <iomanip>

using namespace std;

/*
 * NoSQL Fundamentals:
 * A document-oriented storage simulation using C++17.
 *
 * Demonstrates:
 * - Flexible document structures.
 * - Heterogeneous product attributes.
 * - Document insertion and validation.
 * - Attribute-based queries.
 * - Deletion and duplicate prevention.
 */

using Attribute = variant<string, int, double, bool>;

struct Product {
    string id;
    string name;
    string category;
    double price;
    map<string, Attribute> attributes;
};

class DocumentStore {
private:
    map<string, Product> documents;

    static bool validText(const string& value, size_t maxLength) {
        return !value.empty() &&
               value.size() <= maxLength &&
               value.find_first_not_of(" \t\n\r") != string::npos;
    }

    static void validate(const Product& product) {
        if (!validText(product.id, 100)) {
            throw invalid_argument("Invalid document ID.");
        }

        if (!validText(product.name, 200)) {
            throw invalid_argument("Invalid product name.");
        }

        if (!validText(product.category, 100)) {
            throw invalid_argument("Invalid category.");
        }

        if (product.price < 0 || !isfinite(product.price)) {
            throw invalid_argument("Invalid product price.");
        }

        for (const auto& [key, value] : product.attributes) {
            if (!validText(key, 100)) {
                throw invalid_argument("Invalid attribute key.");
            }

            if (holds_alternative<double>(value)) {
                double number = get<double>(value);

                if (!isfinite(number)) {
                    throw invalid_argument("Invalid numeric attribute.");
                }
            }
        }
    }

public:
    void insert(const Product& product) {
        validate(product);

        if (documents.find(product.id) != documents.end()) {
            throw invalid_argument("Duplicate document ID.");
        }

        if (documents.size() >= 100000) {
            throw runtime_error("Document store capacity reached.");
        }

        documents.emplace(product.id, product);
    }

    vector<Product> findByCategory(const string& category) const {
        if (!validText(category, 100)) {
            throw invalid_argument("Invalid category query.");
        }

        vector<Product> results;

        for (const auto& [id, product] : documents) {
            if (product.category == category) {
                results.push_back(product);
            }
        }

        return results;
    }

    vector<Product> findByAttribute(
        const string& key,
        const Attribute& expected
    ) const {
        if (!validText(key, 100)) {
            throw invalid_argument("Invalid attribute key.");
        }

        vector<Product> results;

        for (const auto& [id, product] : documents) {
            auto it = product.attributes.find(key);

            if (it != product.attributes.end() &&
                it->second == expected) {
                results.push_back(product);
            }
        }

        return results;
    }

    bool remove(const string& id) {
        return documents.erase(id) > 0;
    }

    size_t count() const {
        return documents.size();
    }

    void display() const {
        for (const auto& [id, product] : documents) {
            cout << "\nID: " << product.id
                 << "\nName: " << product.name
                 << "\nCategory: " << product.category
                 << "\nPrice: " << product.price
                 << "\nAttributes:\n";

            for (const auto& [key, value] : product.attributes) {
                cout << "  " << key << ": ";

                visit([](const auto& item) {
                    cout << boolalpha << item;
                }, value);

                cout << '\n';
            }
        }
    }
};

void demonstrateRelationalLimitations() {
    cout << "\nRELATIONAL DATABASE LIMITATIONS\n";
    cout << "--------------------------------\n";

    vector<string> limitations = {
        "Fixed schemas require planned structural changes.",
        "Heterogeneous attributes may require additional columns.",
        "Sparse data can generate many NULL values.",
        "Schema changes may require migrations.",
        "Nested structures can require multiple JOIN operations.",
        "Horizontal scaling requires additional architecture."
    };

    for (const auto& limitation : limitations) {
        cout << "- " << limitation << '\n';
    }
}

void demonstrateNoSQL() {
    DocumentStore store;

    Product laptop{
        "P001",
        "Laptop",
        "Electronics",
        75000,
        {
            {"processor", string("Intel i7")},
            {"ram_gb", 16},
            {"storage_gb", 512}
        }
    };

    Product smartphone{
        "P002",
        "Smartphone",
        "Electronics",
        35000,
        {
            {"camera_mp", 50},
            {"battery_mah", 5000},
            {"screen_inches", 6.5}
        }
    };

    Product chair{
        "P003",
        "Office Chair",
        "Furniture",
        8500,
        {
            {"material", string("Mesh")},
            {"adjustable", true},
            {"weight_capacity_kg", 120}
        }
    };

    cout << "\nNOSQL DOCUMENT STORE\n";
    cout << "--------------------\n";

    store.insert(laptop);
    store.insert(smartphone);
    store.insert(chair);

    cout << "Documents inserted: " << store.count() << '\n';

    cout << "\nAll documents:";
    store.display();

    cout << "\n\nElectronics products:\n";

    for (const auto& product : store.findByCategory("Electronics")) {
        cout << product.id << " - " << product.name << '\n';
    }

    cout << "\nProducts with 16 GB RAM:\n";

    for (const auto& product :
         store.findByAttribute("ram_gb", Attribute(16))) {
        cout << product.name << '\n';
    }

    cout << "\nValidation tests:\n";

    try {
        store.insert(laptop);
    } catch (const exception& error) {
        cout << "Rejected: " << error.what() << '\n';
    }

    try {
        Product invalid{
            "P004",
            "",
            "Electronics",
            1000,
            {}
        };

        store.insert(invalid);
    } catch (const exception& error) {
        cout << "Rejected: " << error.what() << '\n';
    }

    cout << "\nDelete P003: " << boolalpha
         << store.remove("P003") << '\n';

    cout << "Remaining documents: " << store.count() << '\n';
}

int main() {
    try {
        demonstrateRelationalLimitations();
        demonstrateNoSQL();
    } catch (const exception& error) {
        cerr << "Application error: " << error.what() << '\n';
        return 1;
    }

    return 0;
}
