"""The business pack's checks. The core calls gaps() and numbers() with the board's items; each item is
{"id", "type", "term", "title", "evidence": [{"trust", ...}], "rel": {relation: [ids]}, "fields": {name: text}}."""


def gaps(items):
    """Where the board is unconnected: [[id, text]]. For the operator and the agent to fill, by reading or asking."""
    out = []
    flowed = {t for i in items for t in i["rel"].get("flowsTo", [])}
    for i in items:
        f, rel = i["fields"], i["rel"]
        if i["type"] == "activity" and not f.get("kind", "").endswith(("Event", "Gateway")):
            if not rel.get("performedBy"):
                out.append([i["id"], f"Who does “{i['title']}”?"])
            if not rel.get("uses") and not rel.get("produces"):
                out.append([i["id"], f"What is used or written down in “{i['title']}”?"])
        if i["type"] == "activity" and not rel.get("flowsTo") and i["id"] not in flowed:
            out.append([i["id"], f"Where does “{i['title']}” sit in the process?"])
    return out


def figure(value, unit=""):
    """'400000', 'GBP' -> '£400,000'; '16', '% on cost' -> '16% on cost'; text without a number stays as it is."""
    value, unit = str(value or "").strip(), str(unit or "").strip()
    try:
        number = float(value.replace(",", ""))
    except ValueError:
        return value
    shown = f"{number:,.0f}" if number.is_integer() else f"{number:,.2f}".rstrip("0").rstrip(".")
    if unit.upper() in ("GBP", "£"):
        return f"£{shown}"
    if unit.startswith("%"):
        return f"{shown}{unit}"
    return f"{shown} {unit}".strip()


def numbers(items):
    """The headline figures, for the top of the board and the dashboard."""
    return [{"id": i["id"], "title": i["title"], "value": figure(i["fields"].get("value"), i["fields"].get("unit")),
             "target": figure(i["fields"].get("target"), i["fields"].get("unit"))}
            for i in items if i["type"] == "measure"]
