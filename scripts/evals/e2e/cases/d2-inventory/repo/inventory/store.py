import json
import os

from .models import Item


class StoreError(Exception):
    pass


class Store:
    """Items kept in one JSON file: {"items": {sku: item_dict}}."""

    def __init__(self, path):
        self.path = path
        self.items = {}
        if os.path.exists(path):
            with open(path) as f:
                data = json.load(f)
            self.items = {sku: Item.from_dict(d) for sku, d in data.get("items", {}).items()}

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"items": {s: i.to_dict() for s, i in self.items.items()}}, f, indent=2, sort_keys=True)
        os.replace(tmp, self.path)

    def add(self, sku, name, quantity=0):
        if sku in self.items:
            raise StoreError(f"duplicate sku: {sku}")
        if quantity < 0:
            raise StoreError("quantity must be >= 0")
        self.items[sku] = Item(sku, name, quantity)
        self.save()
        return self.items[sku]

    def get(self, sku):
        try:
            return self.items[sku]
        except KeyError:
            raise StoreError(f"unknown sku: {sku}") from None

    def list(self):
        return sorted(self.items.values(), key=lambda i: i.sku)
