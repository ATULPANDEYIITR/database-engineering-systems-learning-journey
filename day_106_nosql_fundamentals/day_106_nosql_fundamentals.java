import java.util.*;
import java.nio.charset.StandardCharsets;

/*
 * NoSQL Fundamentals:
 * Demonstrates document-oriented storage and flexible schemas.
 *
 * Java 17 implementation.
 */

public class NoSQLFundamentals {

    static class Product {
        private final String id;
        private final String name;
        private final String category;
        private final double price;
        private final Map<String, Object> attributes;

        Product(
            String id,
            String name,
            String category,
            double price,
            Map<String, Object> attributes
        ) {
            this.id = id;
            this.name = name;
            this.category = category;
            this.price = price;
            this.attributes = new HashMap<>(attributes);
        }

        String getId() {
            return id;
        }

        String getCategory() {
            return category;
        }

        Map<String, Object> getAttributes() {
            return Collections.unmodifiableMap(attributes);
        }

        void display() {
            System.out.println("\nID: " + id);
            System.out.println("Name: " + name);
            System.out.println("Category: " + category);
            System.out.println("Price: " + price);
            System.out.println("Attributes: " + attributes);
        }
    }

    static class DocumentStore {
        private final Map<String, Product> documents = new HashMap<>();

        private static boolean validText(String value, int maxLength) {
            return value != null
                && !value.isBlank()
                && value.length() <= maxLength;
        }

        private void validate(Product product) {
            Objects.requireNonNull(product, "Product cannot be null.");

            if (!validText(product.id, 100)) {
                throw new IllegalArgumentException("Invalid document ID.");
            }

            if (!validText(product.name, 200)) {
                throw new IllegalArgumentException("Invalid product name.");
            }

            if (!validText(product.category, 100)) {
                throw new IllegalArgumentException("Invalid category.");
            }

            if (!Double.isFinite(product.price) || product.price < 0) {
                throw new IllegalArgumentException("Invalid price.");
            }

            if (product.attributes.size() > 100) {
                throw new IllegalArgumentException("Too many attributes.");
            }

            for (Map.Entry<String, Object> entry :
                    product.attributes.entrySet()) {

                if (!validText(entry.getKey(), 100)) {
                    throw new IllegalArgumentException(
                        "Invalid attribute key."
                    );
                }

                validateAttribute(entry.getValue());
            }
        }

        private void validateAttribute(Object value) {
            if (value == null) {
                return;
            }

            if (value instanceof String text) {
                if (text.length() > 10000) {
                    throw new IllegalArgumentException(
                        "Attribute string is too long."
                    );
                }
                return;
            }

            if (value instanceof Integer ||
                value instanceof Long ||
                value instanceof Boolean) {
                return;
            }

            if (value instanceof Double number) {
                if (!Double.isFinite(number)) {
                    throw new IllegalArgumentException(
                        "Invalid numeric attribute."
                    );
                }
                return;
            }

            throw new IllegalArgumentException(
                "Unsupported attribute data type."
            );
        }

        void insert(Product product) {
            validate(product);

            if (documents.containsKey(product.getId())) {
                throw new IllegalArgumentException(
                    "Duplicate document ID: " + product.getId()
                );
            }

            if (documents.size() >= 100000) {
                throw new IllegalStateException(
                    "Document store capacity reached."
                );
            }

            documents.put(product.getId(), product);
        }

        List<Product> findByCategory(String category) {
            if (!validText(category, 100)) {
                throw new IllegalArgumentException(
                    "Invalid category query."
                );
            }

            return documents.values()
                .stream()
                .filter(p -> p.getCategory().equalsIgnoreCase(category))
                .toList();
        }

        List<Product> findByAttribute(String key, Object value) {
            if (!validText(key, 100)) {
                throw new IllegalArgumentException(
                    "Invalid attribute key."
                );
            }

            return documents.values()
                .stream()
                .filter(p ->
                    p.getAttributes().containsKey(key) &&
                    Objects.equals(p.getAttributes().get(key), value)
                )
                .toList();
        }

        boolean delete(String id) {
            return documents.remove(id) != null;
        }

        int count() {
            return documents.size();
        }

        void displayAll() {
            documents.values().stream()
                .sorted(Comparator.comparing(Product::getId))
                .forEach(Product::display);
        }
    }

    static void demonstrateRelationalLimitations() {
        System.out.println("\nRELATIONAL DATABASE LIMITATIONS");
        System.out.println("--------------------------------");

        List<String> limitations = List.of(
            "Fixed schemas require planned structural changes.",
            "Different attributes may require additional columns.",
            "Sparse records can create many NULL values.",
            "Schema modifications may require migrations.",
            "Nested data can require additional JOIN operations.",
            "Horizontal scaling requires additional infrastructure."
        );

        limitations.forEach(item -> System.out.println("- " + item));
    }

    static void demonstrateNoSQL() {
        DocumentStore store = new DocumentStore();

        Product laptop = new Product(
            "P001",
            "Laptop",
            "Electronics",
            75000,
            Map.of(
                "processor", "Intel i7",
                "ram_gb", 16,
                "storage_gb", 512
            )
        );

        Product smartphone = new Product(
            "P002",
            "Smartphone",
            "Electronics",
            35000,
            Map.of(
                "camera_mp", 50,
                "battery_mah", 5000,
                "screen_inches", 6.5
            )
        );

        Product chair = new Product(
            "P003",
            "Office Chair",
            "Furniture",
            8500,
            Map.of(
                "material", "Mesh",
                "adjustable", true,
                "weight_capacity_kg", 120
            )
        );

        System.out.println("\nNOSQL DOCUMENT STORE");
        System.out.println("--------------------");

        store.insert(laptop);
        store.insert(smartphone);
        store.insert(chair);

        System.out.println("Documents inserted: " + store.count());

        System.out.println("\nAll documents:");
        store.displayAll();

        System.out.println("\nElectronics products:");

        store.findByCategory("Electronics")
            .forEach(p -> System.out.println(p.getId() + " - " + p.name));

        System.out.println("\nProducts with 16 GB RAM:");

        store.findByAttribute("ram_gb", 16)
            .forEach(p -> System.out.println(p.name));

        System.out.println("\nValidation tests:");

        try {
            store.insert(laptop);
        } catch (IllegalArgumentException exception) {
            System.out.println("Rejected: " + exception.getMessage());
        }

        try {
            store.insert(new Product(
                "P004",
                "",
                "Electronics",
                1000,
                Map.of()
            ));
        } catch (IllegalArgumentException exception) {
            System.out.println("Rejected: " + exception.getMessage());
        }

        System.out.println("\nDelete P003: " + store.delete("P003"));
        System.out.println("Remaining documents: " + store.count());
    }

    public static void main(String[] args) {
        try {
            demonstrateRelationalLimitations();
            demonstrateNoSQL();
        } catch (RuntimeException exception) {
            System.err.println(
                "Application error: " + exception.getMessage()
            );
            System.exit(1);
        }
    }
}
