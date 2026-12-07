# Draft: the PET replay cell (not active; a person must mark it)

From Morphogen's answer (2026-12-07). Contract rule: the mapper never writes `morphogen.local.yaml`, and a person marks cells,
so this is a draft in docs, not a `catalog-info.yaml` in the repo root.

## Pin
Morphogen `main` at 7447696 (merge of #126; includes #125 and 8o). Substrate's 0.9.0 (d945a9c) predates the verdict budget,
trunk check and per_case rule, so a verdict on it would not be trustworthy. A v0.10.1 tag is the owner's call.

## Cell (to go in a `catalog-info.yaml` once the files below exist)
```yaml
apiVersion: backstage.io/v1alpha1
kind: Component
metadata: {name: pet-replay-policy}
spec:
  type: service
  lifecycle: experimental
  owner: user:default/OWNER
  morphogen:
    change: policy/pet_policy.py#NONE_MIN in 0.0..1.0
    run: python policy/replay.py
    score: python policy/score_pet.py
    better: {f1: {higher: true, min: 0.01, gain: absolute, aggregate: mean}}
    tests: python -m unittest -q policy.test_pet_policy
    rounds: {warmup: 0, repeats: 2, max_repeats: 2}
```
Open work before it can run: `policy/` does not exist. Today's code is `bench/pet_policy.py` (GLiNER tiers),
`bench/pet_run.py`, `bench/score_pet.py`. They must be re-pointed at the spaCy corpus, with `NONE_MIN` the only changeable
setting; the metric key (`f1` here, a placeholder; use the scorer's real key, probably accuracy) must match the scorer's per_case key.

## Operator file (`morphogen.local.yaml`, uncommitted, written by the owner)
```yaml
trunk: main
sandbox: podman
sandbox_image: <image@sha256:... with spaCy; Morphogen does not pin by digest yet>
evidence_file: /path/graphboard/can/read/evidence.jsonl
cells:
  pet-replay-policy:
    private: /outside/pet/test      # 17 documents
    search: /outside/pet/dev        # 28 documents
    inputs: /outside/pet/inputs     # records only; keep outside the repo
    verdicts: 1
    alpha: 0.01
```
With 17 groups and alpha 0.01, a pass needs about 14 of 17 documents improved (sign test over changed groups; at least 7 must change).

## Substrate
Request: `morphogen/request.py` docstring. Verdict: `schemas/evidence-record.v1.json`, `morphogen/pullrequest.py`.
Judge user: `morphogen/intake.py`, README "A judge the author cannot reach". Not written yet: setup guide, `intake doctor`.

## Release checklist to mirror (from Morphogen)
LICENSE (owner's choice; Morphogen uses Apache-2.0), CHANGELOG.md with dated entries, exact pins, license check on dependencies,
README opening and state current, stale branches tagged or deleted. graphboard has none of LICENSE, CHANGELOG, or pins yet.
