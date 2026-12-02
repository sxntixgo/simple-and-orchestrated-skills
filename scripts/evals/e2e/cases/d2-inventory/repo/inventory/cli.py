import argparse
import sys

from .store import Store, StoreError


def main(argv=None):
    p = argparse.ArgumentParser(prog="inventory")
    p.add_argument("--db", default="inventory.json")
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("add")
    a.add_argument("sku")
    a.add_argument("name")
    a.add_argument("--qty", type=int, default=0)
    sub.add_parser("list")
    args = p.parse_args(argv)
    store = Store(args.db)
    try:
        if args.cmd == "add":
            store.add(args.sku, args.name, args.qty)
        elif args.cmd == "list":
            for it in store.list():
                print(f"{it.sku}\t{it.name}\t{it.quantity}")
    except StoreError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
