"""What if the quote calculator's hours matched the hours jobs really take?

    python analysis/what_if_labour.py > analysis/what-if-labour.md

Reads the calculator's constants from material/quote-calculator.md and the jobs from material/jobs.csv, and cites
the line each input came from. Standard library only.
"""

import csv
import re
import statistics as st
from datetime import date
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
CALC, JOBS = "material/quote-calculator.md", "material/jobs.csv"


def constant(name):
    """A value from the calculator's table, with the line it is on."""
    for n, line in enumerate((HERE / CALC).read_text().splitlines(), 1):
        cells = [c.strip() for c in line.split("|")]
        if len(cells) > 3 and cells[2] == name:
            return float(re.sub(r"[^\d.]", "", cells[3].split("/")[0])), f"{CALC}:L{n}"
    raise KeyError(name)


def line_of(path, text):
    """FILE:Ln for the first line containing TEXT."""
    for n, line in enumerate((HERE / path).read_text().splitlines(), 1):
        if text in line:
            return f"{path}:L{n}"
    raise KeyError(text)


def money(x):
    return f"£{x:,.0f}"


def main():
    c = {k: constant(k) for k in ("Carcass, Standard", "Carcass, Premium", "Worktop, laminate", "Worktop, oak",
                                   "Worktop, quartz", "Worktop waste", "Hours per cabinet", "Hours per worktop metre",
                                   "Fixed hours per job", "Labour rate", "Margin")}
    v = {k: x for k, (x, _) in c.items()}
    waste, margin = v["Worktop waste"] / 100, v["Margin"] / 100

    def price(job, stretch=1.0):
        """The calculator's price, with every hours constant multiplied by STRETCH."""
        cabinets, metres = int(job["cabinets"]), float(job["worktop_m"])
        materials = (cabinets * v[f"Carcass, {job['range'].title()}"]
                     + metres * v[f"Worktop, {job['worktop_material']}"] * (1 + waste))
        hours = (cabinets * v["Hours per cabinet"] + metres * v["Hours per worktop metre"] + v["Fixed hours per job"])
        return round((materials + hours * stretch * v["Labour rate"]) * (1 + margin), -1), hours

    rows = list(csv.DictReader(open(HERE / JOBS)))
    done = [r for r in rows if r["actual_labour_hours"]]
    assert all(price(r)[0] == float(r["quoted_price"]) for r in rows), "the calculator no longer reproduces the quotes"
    ratios = sorted(float(r["actual_labour_hours"]) / price(r)[1] for r in done)
    q1, med, q3 = st.quantiles(ratios, n=4)
    # The year to March 2026: jobs signed off (fit_end) in it, as the overview's numbers are.
    year = [r for r in done if date(2025, 4, 1) <= date.fromisoformat(r["fit_end"]) <= date(2026, 3, 31)]

    def extra(stretch, jobs):
        return sum(price(r, stretch)[0] - float(r["quoted_price"]) for r in jobs)

    def realised(stretch, r):
        cost = float(r["actual_materials"]) + float(r["actual_labour_hours"]) * v["Labour rate"]
        return (price(r, stretch)[0] - cost) / cost

    def materials(r):
        cabinets, metres = int(r["cabinets"]), float(r["worktop_m"])
        return cabinets * v[f"Carcass, {r['range'].title()}"] + metres * v[f"Worktop, {r['worktop_material']}"] * (1 + waste)

    bills = st.median(float(r["actual_materials"]) / materials(r) for r in done)
    rise = st.median((price(r, med)[0] / float(r["quoted_price"]) - 1) for r in year)
    now, then = st.median(realised(1, r) for r in done), st.median(realised(med, r) for r in done)
    lost = [r for r in rows if r["outcome"] == "lost"]
    on_price = sum(r["lost_reason"] == "price" for r in lost)
    cite = lambda k: c[k][1]
    print(f"""# What if the quote calculator's hours matched the hours jobs really take?

**{money(extra(med, year))} more in the year to March 2026**, from the {len(year)} kitchens signed off that year, had the
same customers paid the corrected prices ({money(extra(q1, year))} to {money(extra(q3, year))}, depending on how far the hours are raised).

## How it is worked out

1. The calculator prices a job from four inputs and its constants, and reproduces all {len(rows)} quoted prices in
   the job sheet exactly. Its hours: {v['Hours per cabinet']:g} per cabinet ({cite('Hours per cabinet')}),
   {v['Hours per worktop metre']:g} per worktop metre ({cite('Hours per worktop metre')}), {v['Fixed hours per job']:g}
   fixed ({cite('Fixed hours per job')}); at £{v['Labour rate']:g} an hour ({cite('Labour rate')}), plus
   {v['Margin']:g}% ({cite('Margin')}).
2. On the {len(done)} jobs with timesheets ({JOBS}, `actual_labour_hours`), jobs took a median **{med:.2f} times**
   the calculator's hours; a quarter took under {q1:.2f} times, a quarter over {q3:.2f} times.
3. Multiply the three hours constants by {med:.2f} and price each job again. For the {len(year)} kitchens signed off
   in the year to March 2026 (`fit_end`), the prices add up to {money(extra(med, year))} more; with {q1:.2f} or
   {q3:.2f} instead, {money(extra(q1, year))} or {money(extra(q3, year))}.
4. That is a median price rise of **{rise:.0%}** a kitchen. On all {len(done)} jobs, the margin actually made on
   cost would have been a median {then:.0%} instead of {now:.0%}; the aim is {v['Margin']:g}%.

## What it assumes

- The same customers would have bought at the higher prices. They might not: {on_price} of the {len(lost)} lost
  jobs were lost on price (`lost_reason`).
- The timesheets are right. They count workshop and fitting hours only, so office time is
  not in the cost, and the real shortfall is larger ({line_of("material/jobs.md", "| actual_labour_hours |")}).
- Materials are left as they are. Supplier bills ran a median {bills:.2f} times the calculator's materials
  ({JOBS}, `actual_materials`): a smaller gap, not counted here.

## What would change it

- Office and design hours on the timesheets would raise it.
- Cutting the hours, rather than raising prices, would give the same margin without the price risk.

## What it does not say

Whether to raise prices, cut hours or both, or which jobs overrun and why. That is the next question.
""")


if __name__ == "__main__":
    main()
