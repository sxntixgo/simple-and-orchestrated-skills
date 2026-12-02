from dataclasses import dataclass, asdict


@dataclass
class Item:
    sku: str
    name: str
    quantity: int = 0

    def to_dict(self):
        return asdict(self)

    @classmethod
    def from_dict(cls, d):
        return cls(**d)
