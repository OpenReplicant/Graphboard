"""What stops being true, kept on the item it was true of.

When a value or link is replaced, the old one goes to the item's `was:` list with the day it stopped. The current value
stays plain, nothing new becomes an item, and nothing else on the item is touched. The core calls note() on each change
and read() when it builds the board; leave those two doing nothing and there is no history."""

import contextlib
import datetime
import threading

UNTRACKED = {"evidence", "proof", "requires", "derive", "link_fields"}   # support and rules, not what is so
KEYS = {"property", "value", "until"}


_fixed = threading.local()      # the day replaying the ledger says it is, in this thread only


def today():
    """The day as an ISO date: today, or the day of the ledger line being replayed."""
    return getattr(_fixed, "day", None) or datetime.date.today().isoformat()


@contextlib.contextmanager
def on(day):
    """While replaying a line saved on DAY, what stopped being so stopped on DAY, as it did then."""
    was, _fixed.day = getattr(_fixed, "day", None), day
    try:
        yield
    finally:
        _fixed.day = was


def many(value):
    return [] if value is None else value if isinstance(value, list) else [value]


def replaced(old, new):
    """What of OLD stops being so when NEW takes its place: None if nothing does, as when a list only grows."""
    if old is None or old == new:
        return None
    if isinstance(old, list) or isinstance(new, list):
        kept = {str(v) for v in many(new)}
        gone = [v for v in many(old) if str(v) not in kept]
        return (gone if isinstance(old, list) else gone[0]) if gone else None
    return old


def note(fields, change, because, as_of=None):
    """Before CHANGE (field -> new value, None to remove) is applied to an item's FIELDS, record what it replaces.
    BECAUSE: the evidence lines sent with it. AS_OF: the day it stopped being so, if that was not today."""
    day = today()
    for key, value in change.items():
        gone = None if key in UNTRACKED else replaced(fields.get(key), value)
        if gone is not None:
            fields.setdefault("was", []).append(
                {"property": key, "value": gone, "until": str(as_of or day),
                 **({"recorded": day} if as_of else {}), **({"because": list(because)} if because else {})})


def read(written):
    """An item's was: as written -> (entries as text, what is wrong with it or None)."""
    entries = [{"property": str(w["property"]), "value": ", ".join(str(v) for v in many(w["value"])), "until": str(w["until"]),
                **({"from": str(w["from"])} if w.get("from") else {})}       # said of an item since merged into this one
               for w in many(written) if isinstance(w, dict) and KEYS <= set(w)]
    return entries, None if len(entries) == len(many(written)) else "was: each entry needs property, value and until"
