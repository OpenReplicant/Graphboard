"""The routing a Morphogen cell may tune: two numbers. Everything else here stays as the base has it.

Two tiers over recorded PET decisions: GLiNER's proposal is accepted when its score is at least GLINER_MIN; otherwise the
decision model's best type is used when its answer is at least DECIDER_MIN, else `none`. A case that falls to the decision
model counts as one call."""

GLINER_MIN = 0.85
DECIDER_MIN = 0.65
TYPES = ("Actor", "Activity", "Activity Data")


def route(record):
    """(label, call) for one recorded span; call is 1 when the decision model was needed."""
    p = record.get("proposed")
    if p and p["score"] >= GLINER_MIN:
        return p["label"], 0
    best = max(TYPES, key=lambda k: record["answers"][k])
    return (best if record["answers"][best] >= DECIDER_MIN else "none"), 1
