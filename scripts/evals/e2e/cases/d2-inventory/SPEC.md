# Spec: stock movements, low-stock alerts and history

The `inventory` package (models, JSON store, argparse CLI) only adds and lists items. Add stock
movements. Keep the existing behaviour and the JSON file backwards compatible (a file written by
the current code must still load; missing new fields take their defaults).

## Store API (`inventory/store.py`)
- `receive(sku, qty, note="")` → the updated `Item`: adds `qty` (an int > 0) to the quantity.
- `ship(sku, qty, note="")` → the updated `Item`: removes `qty` (int > 0). If that would take the
  quantity below zero, raise `StoreError` and change nothing.
- `set_threshold(sku, threshold)`: the low-stock threshold (int >= 0; default 0 for every item).
- `low_stock()` → items whose quantity is **strictly below** their threshold, sorted by sku.
- `history(sku)` → that item's movements, oldest first, each a dict
  `{"kind": "receive"|"ship", "qty": int, "note": str, "balance": int}` where `balance` is the
  quantity after the movement. `add()` with a starting quantity > 0 records a first `receive`
  movement with note `"initial"`.
- Unknown sku → `StoreError`; `qty`/`threshold` that is not an int in range (including `bool`)
  → `StoreError`.
- Every change is saved to the JSON file, so a new `Store(path)` sees it (history included).

## CLI (`python3 -m inventory.cli --db FILE …`)
- `receive SKU QTY [--note TEXT]`, `ship SKU QTY [--note TEXT]`, `threshold SKU N`.
- `list --low`: only low-stock items, same line format as `list`.
- `history SKU`: one line per movement: `kind<TAB>qty<TAB>balance<TAB>note`.
- Errors print `error: <message>` to stderr and exit with code 2 (as today).

Add tests for the new behaviour.
