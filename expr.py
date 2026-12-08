"""Small expressions over properties, for values that follow from other values and for rules between them.

    module * teeth                    a property of the item itself
    @pinion.teeth                     another item's property
    @self.bore                        the item that states the rule (a slot, a port)
    sum(@<partOf.mass)                over the items that point here by a relation
    sum(@>needs.cost)                 over the items this one points to
    + - * / ** %, comparisons, and, or, not; sum min max abs round sqrt count

Nothing else is evaluated: no names, calls or attributes beyond these."""

import ast
import math
import operator
import re

REF = re.compile(r"@([<>])?([A-Za-z][\w-]*)\.([A-Za-z]\w*)")
BINARY = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul, ast.Div: operator.truediv,
          ast.Mod: operator.mod, ast.Pow: operator.pow}
COMPARE = {ast.Eq: operator.eq, ast.NotEq: operator.ne, ast.Lt: operator.lt, ast.LtE: operator.le,
           ast.Gt: operator.gt, ast.GtE: operator.ge}
FUNCTIONS = {"sum": lambda *a: sum(flat(a)), "min": lambda *a: min(flat(a)), "max": lambda *a: max(flat(a)),
             "count": lambda *a: len(flat(a)), "abs": abs, "round": round, "sqrt": math.sqrt}


class Unknown(Exception):
    """A value the board does not hold; the message says which."""


def flat(args):
    return [v for a in args for v in (a if isinstance(a, list) else [a])]


def value(raw):
    """Numbers written as text count as numbers."""
    if isinstance(raw, list):
        return [value(v) for v in raw]
    if isinstance(raw, str):
        try:
            return float(raw) if "." in raw else int(raw)
        except ValueError:
            return raw.strip().lower()
    return raw


def parse(text):
    """(tree, refs). Raises ValueError for anything not listed above."""
    text, refs = str(text), []
    if len(text) > 300:
        raise ValueError("expression too long")

    def keep(match):
        refs.append(match.groups())
        return f"__ref{len(refs) - 1}"

    try:
        tree = ast.parse(REF.sub(keep, text), mode="eval").body
    except SyntaxError:
        raise ValueError(f"not an expression I can read: {text}")
    allowed = (ast.BinOp, ast.UnaryOp, ast.BoolOp, ast.Compare, ast.Call, ast.Name, ast.Constant, ast.Load, ast.And,
               ast.Or, ast.Not, ast.USub, ast.UAdd, *BINARY, *COMPARE)
    for node in ast.walk(tree):
        if not isinstance(node, allowed):
            raise ValueError(f"not allowed in an expression: {text}")
        if isinstance(node, ast.Call) and not (isinstance(node.func, ast.Name) and node.func.id in FUNCTIONS and not node.keywords):
            raise ValueError(f"not a function I know in: {text}")
    return tree, refs


def evaluate(text, lookup):
    """LOOKUP(kind, name, prop): kind None for a bare property (name None), '' for @item.prop, '<' or '>' for a
    relation. It returns the value or raises Unknown."""
    tree, refs = parse(text)

    def run(node):
        if isinstance(node, ast.Constant):
            return value(node.value)
        if isinstance(node, ast.Name):
            if node.id.startswith("__ref"):
                kind, name, prop = refs[int(node.id[5:])]
                return value(lookup(kind or "", name, prop))
            return value(lookup(None, None, node.id))
        if isinstance(node, ast.UnaryOp):
            v = run(node.operand)
            return (not v) if isinstance(node.op, ast.Not) else -v if isinstance(node.op, ast.USub) else +v
        if isinstance(node, ast.BoolOp):
            values = (run(v) for v in node.values)
            return all(values) if isinstance(node.op, ast.And) else any(values)
        if isinstance(node, ast.BinOp):
            a, b = run(node.left), run(node.right)
            if not all(isinstance(v, (int, float)) for v in (a, b)):
                raise ValueError(f"arithmetic needs numbers: {text}")
            if isinstance(node.op, ast.Pow) and (abs(b) > 12 or abs(a) > 1e12):
                raise ValueError("power too large")
            return BINARY[type(node.op)](a, b)
        if isinstance(node, ast.Compare):
            left = run(node.left)
            for op, right in zip(node.ops, node.comparators):
                right = run(right)
                if not COMPARE[type(op)](left, right):
                    return False
                left = right
            return True
        return FUNCTIONS[node.func.id](*[run(a) for a in node.args])

    try:
        return run(tree)
    except (TypeError, ZeroDivisionError, OverflowError, ValueError) as e:
        raise ValueError(f"cannot work out {text}: {e}")
