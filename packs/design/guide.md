# The design module

## Slots, options, catalogs

- A **slot** is something needed; say what an option must be like to fill it.
- An **option** (or any item) that could fill it gets `fills: <slot>`.
- A **catalog** holds options, or places to search for them; its entries get `listedIn: <catalog>`.

Give a slot what it `requires` of properties, e.g. `requires: {license: {one_of: [MIT]}, teeth: {min: 30}}`
(operators: equals, one_of, has, min, max; `"@item.property"` takes the value from another item). Give options those
properties, with `proof: {property: evidence line}`. `candidates` then says which fit, which fail and why, and what
is unknown: turn unknowns into questions or searches, and say when a fit rests on unsourced properties.

When a slot comes up, look in this board and `catalog_find` before searching further.

Values that follow from others go in `derive: {property: expression}` (`module * teeth`, `@pinion.teeth`,
`sum(@<partOf.mass)`), never typed in by hand. Rules between properties go in `requires: {that: [expression]}`.

## Knobs

Something tuned on a part, not filled by alternatives, is a `parameter` item (`paramOf` the part) with `value`,
`default`, `min`, `max`, `choices`, `unit`. Use a `slot` when the candidates are things with properties of their own.

## Ports and connections

Where how parts join matters, give a part `port` items (`portOf`) saying what each offers and `requires` of the other
side, and a `connection` item that `joins` two ports, with its own sources. `connections` judges them.
