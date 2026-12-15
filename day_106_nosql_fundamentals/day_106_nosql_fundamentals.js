"use strict";

/*
 * NoSQL Fundamentals:
 * Demonstrates flexible document storage and querying.
 * Compatible with modern Node.js versions.
 */

class DocumentStore {
    constructor() {
        this.documents = new Map();
        this.maxDocumentSize = 1_000_000;
    }

    validate(document) {
        if (
            document === null ||
            typeof document !== "object" ||
            Array.isArray(document)
        ) {
            throw new TypeError("Document must be an object.");
        }

        const { id, name, category } = document;

        if (typeof id !== "string" || !id.trim() || id.length > 100) {
            throw new Error("Invalid document ID.");
        }

        if (typeof name !== "string" || !name.trim() || name.length > 200) {
            throw new Error("Invalid document name.");
        }

        if (
            typeof category !== "string" ||
            !category.trim() ||
            category.length > 100
        ) {
            throw new Error("Invalid category.");
        }

        if (
            document.attributes !== undefined &&
            (
                document.attributes === null ||
                typeof document.attributes !== "object" ||
                Array.isArray(document.attributes)
            )
        ) {
            throw new Error("Attributes must be an object.");
        }

        const serialized = JSON.stringify(document);

        if (serialized === undefined) {
            throw new Error("Document is not serializable.");
        }

        if (Buffer.byteLength(serialized, "utf8") > this.maxDocumentSize) {
            throw new Error("Document exceeds the size limit.");
        }
    }

    insert(document) {
        this.validate(document);

        if (this.documents.has(document.id)) {
            throw new Error(`Duplicate ID: ${document.id}`);
        }

        this.documents.set(
            document.id,
            JSON.parse(JSON.stringify(document))
        );
    }

    findByCategory(category) {
        if (typeof category !== "string" || !category.trim()) {
            throw new Error("Invalid category query.");
        }

        return Array.from(this.documents.values())
            .filter(
                doc => doc.category.toLowerCase() === category.toLowerCase()
            )
            .map(doc => structuredClone(doc));
    }

    findByAttribute(key, value) {
        if (typeof key !== "string" || !key.trim()) {
            throw new Error("Invalid attribute key.");
        }

        return Array.from(this.documents.values())
            .filter(doc =>
                Object.hasOwn(doc.attributes || {}, key) &&
                doc.attributes[key] === value
            )
            .map(doc => structuredClone(doc));
    }

    delete(id) {
        return this.documents.delete(id);
    }

    getAll() {
        return Array.from(this.documents.values())
            .map(doc => structuredClone(doc));
    }

    count() {
        return this.documents.size;
    }
}

function demonstrateRelationalLimitations() {
    console.log("\nRELATIONAL DATABASE LIMITATIONS");
    console.log("--------------------------------");

    const limitations = [
        "Fixed schemas require planned structural changes.",
        "Different attributes may require additional columns.",
        "Sparse records can generate many NULL values.",
        "Frequent changes require database migrations.",
        "Nested structures can require multiple JOIN operations.",
        "Horizontal scaling can require additional infrastructure."
    ];

    limitations.forEach(item => console.log(`- ${item}`));
}

function demonstrateNoSQL() {
    const store = new DocumentStore();

    const products = [
        {
            id: "P001",
            name: "Laptop",
            category: "Electronics",
            price: 75000,
            attributes: {
                processor: "Intel i7",
                ram_gb: 16,
                storage_gb: 512
            }
        },
        {
            id: "P002",
            name: "Smartphone",
            category: "Electronics",
            price: 35000,
            attributes: {
                camera_mp: 50,
                battery_mah: 5000,
                screen_inches: 6.5
            }
        },
        {
            id: "P003",
            name: "Office Chair",
            category: "Furniture",
            price: 8500,
            attributes: {
                material: "Mesh",
                adjustable: true,
                weight_capacity_kg: 120
            }
        }
    ];

    console.log("\nNOSQL DOCUMENT STORE");
    console.log("--------------------");

    products.forEach(product => store.insert(product));

    console.log("Documents inserted:", store.count());

    console.log("\nAll documents:");
    console.log(JSON.stringify(store.getAll(), null, 2));

    console.log("\nElectronics:");
    console.log(JSON.stringify(
        store.findByCategory("Electronics"),
        null,
        2
    ));

    console.log("\nProducts with 16 GB RAM:");
    console.log(JSON.stringify(
        store.findByAttribute("ram_gb", 16),
        null,
        2
    ));

    console.log("\nValidation tests:");

    try {
        store.insert(products[0]);
    } catch (error) {
        console.log("Rejected:", error.message);
    }

    try {
        store.insert({
            id: "P004",
            name: "Invalid Product",
            category: "Electronics",
            attributes: []
        });
    } catch (error) {
        console.log("Rejected:", error.message);
    }

    console.log("\nDelete P003:", store.delete("P003"));
    console.log("Remaining documents:", store.count());
}

function main() {
    try {
        demonstrateRelationalLimitations();
        demonstrateNoSQL();
    } catch (error) {
        console.error("Application error:", error.message);
        process.exitCode = 1;
    }
}

main();
