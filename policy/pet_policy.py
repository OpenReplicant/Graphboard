"""The one number a Morphogen cell may tune. A span takes the decision model's best type when that answer is at least
NONE_MIN, else `none`."""

NONE_MIN = 0.65
TYPES = ("Actor", "Activity", "Activity Data")


def route(record):
    best = max(TYPES, key=lambda k: record["answers"][k])
    return best if record["answers"][best] >= NONE_MIN else "none"
