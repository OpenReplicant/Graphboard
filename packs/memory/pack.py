"""The memory pack's check on beliefs: a hypothesis has a status, a confidence and a date, and 'supported' needs a source
that is not only the model's memory. Reported as gaps (the agent's to fill), not as problems with the board."""

STATUS = ("proposed", "supported", "refuted", "superseded")


def gaps(items):
    """[[id, text]] for each hypothesis whose status is missing or unknown, whose confidence is not a number from 0 to 1,
    which has no date, or which is supported with only recalled evidence and nothing that tests it."""
    out = []
    tested = {t for i in items for t in i["rel"].get("tests", [])}
    for i in items:
        if i["type"] != "hypothesis":
            continue
        f = i["fields"]
        status = f.get("status", "")
        if status not in STATUS:
            out.append([i["id"], f"“{i['title']}”: status should be one of {', '.join(STATUS)}"])
        try:
            if not 0 <= float(f.get("confidence", "")) <= 1:
                raise ValueError
        except ValueError:
            out.append([i["id"], f"“{i['title']}”: confidence should be a number from 0 to 1"])
        if not f.get("date"):
            out.append([i["id"], f"“{i['title']}”: when was it last assessed (date)?"])
        outside = any(e["trust"] != "recalled" for e in i["evidence"]) or i["id"] in tested
        if status == "supported" and not outside:
            out.append([i["id"], f"“{i['title']}” is supported by what the model recalled only: cite a source or a test, or make it proposed"])
        if status == "superseded" and not any(i["id"] in other["rel"].get("supersedes", []) for other in items):
            out.append([i["id"], f"“{i['title']}” is superseded, but nothing supersedes it"])
    return out
