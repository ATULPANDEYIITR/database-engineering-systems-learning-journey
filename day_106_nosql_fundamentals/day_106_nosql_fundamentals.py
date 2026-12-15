#!/usr/bin/env python3
"""
NoSQL Fundamentals: Why NoSQL Exists and Relational Limitations.

Demonstrates a schema-flexible document database using Python.
Stores heterogeneous product documents, validates records,
supports attribute-based queries, and compares relational
and NoSQL data-modeling approaches.
"""

import json
import logging
from typing import Any

logging.basicConfig(
    level=logging.ERROR,
    format="%(levelname)s: %(message)s"
)


class DocumentStore:
    """Simple in-memory document-oriented database."""

    def __init__(self):
        self.documents: dict[str, dict[str, Any]] = {}

    @staticmethod
    def validate(document: dict) -> None:
        if not isinstance(document, dict):
            raise ValueError("Document must be a dictionary.")

        document_id = document.get("id")
        category = document.get("category")
        name = document.get("name")

        if not isinstance(document_id, str) or not document_id.strip():
            raise ValueError("A valid document ID is required.")

        if not isinstance(category, str) or not category.strip():
            raise ValueError("A valid category is required.")

        if not isinstance(name, str) or not name.strip():
            raise ValueError("A valid name is required.")

        if not isinstance(document.get("attributes", {}), dict):
            raise ValueError("Attributes must be a dictionary.")

        if len(document_id) > 100:
            raise ValueError("Document ID is too long.")

        if len(category) > 100 or len(name) > 200:
            raise ValueError("Category or name exceeds its length limit.")

        try:
            serialized = json.dumps(document, allow_nan=False)
        except (TypeError, ValueError) as exc:
            raise ValueError("Document must contain valid JSON data.") from exc

        if len(serialized.encode("utf-8")) > 1_000_000:
            raise ValueError("Document exceeds the 1 MB size limit.")

    def insert(self, document: dict) -> None:
        self.validate(document)

        document_id = document["id"]

        if document_id in self.documents:
            raise ValueError(f"Duplicate document ID: {document_id}")

        self.documents[document_id] = json.loads(
            json.dumps(document, allow_nan=False)
        )

    def find_by_category(self, category: str) -> list:
        if not isinstance(category, str) or not category.strip():
            raise ValueError("Category cannot be empty.")

        return [
            doc.copy()
            for doc in self.documents.values()
            if doc["category"].casefold() == category.casefold()
        ]

    def find_by_attribute(self, key: str, value: Any) -> list:
        if not isinstance(key, str) or not key.strip():
            raise ValueError("Attribute key cannot be empty.")

        return [
            doc.copy()
            for doc in self.documents.values()
            if doc.get("attributes", {}).get(key) == value
        ]

    def delete(self, document_id: str) -> bool:
        return self.documents.pop(document_id, None) is not None

    def all_documents(self) -> list:
        return [doc.copy() for doc in self.documents.values()]

    def count(self) -> int:
        return len(self.documents)


def demonstrate_relational_limitations():
    print("\nRELATIONAL DATABASE LIMITATIONS")
    print("--------------------------------")
    limitations = [
        "Fixed schemas require planned structural changes.",
        "Different product attributes may require additional columns.",
        "Sparse data can produce many NULL values.",
        "Frequently changing structures require migrations.",
        "Nested data often requires additional tables and JOINs.",
        "Horizontal scaling can require additional architecture."
    ]

    for limitation in limitations:
        print(f"- {limitation}")


def demonstrate_nosql():
    store = DocumentStore()

    products = [
        {
            "id": "P001",
            "name": "Laptop",
            "category": "Electronics",
            "price": 75000,
            "attributes": {
                "processor": "Intel i7",
                "ram_gb": 16,
                "storage_gb": 512
            }
        },
        {
            "id": "P002",
            "name": "Smartphone",
            "category": "Electronics",
            "price": 35000,
            "attributes": {
                "camera_mp": 50,
                "battery_mah": 5000,
                "screen_inches": 6.5
            }
        },
        {
            "id": "P003",
            "name": "Office Chair",
            "category": "Furniture",
            "price": 8500,
            "attributes": {
                "material": "Mesh",
                "adjustable": True,
                "weight_capacity_kg": 120
            }
        }
    ]

    print("NOSQL DOCUMENT STORE")
    print("--------------------")

    for product in products:
        store.insert(product)

    print(f"Documents inserted: {store.count()}")

    print("\nAll documents:")
    print(json.dumps(store.all_documents(), indent=2))

    print("\nElectronics:")
    print(json.dumps(
        store.find_by_category("Electronics"),
        indent=2
    ))

    print("\nProducts with 16 GB RAM:")
    print(json.dumps(
        store.find_by_attribute("ram_gb", 16),
        indent=2
    ))

    print("\nValidation test:")

    try:
        store.insert({
            "id": "P001",
            "name": "Duplicate Laptop",
            "category": "Electronics"
        })
    except ValueError as exc:
        print(f"Rejected: {exc}")

    try:
        store.insert({
            "id": "P004",
            "name": "Invalid Product",
            "category": "Electronics",
            "attributes": "invalid"
        })
    except ValueError as exc:
        print(f"Rejected: {exc}")

    print("\nDelete P003:")
    print(f"Deleted: {store.delete('P003')}")
    print(f"Remaining documents: {store.count()}")


def main():
    try:
        demonstrate_relational_limitations()
        demonstrate_nosql()
    except (ValueError, TypeError) as exc:
        logging.error("Application error: %s", exc)


if __name__ == "__main__":
    main()
