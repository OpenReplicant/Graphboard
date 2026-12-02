# What if the quote calculator's hours matched the hours jobs really take?

**£55,380 more in the year to March 2026**, from the 32 kitchens signed off that year, had the
same customers paid the corrected prices (£41,000 to £69,700, depending on how far the hours are raised).

## How it is worked out

1. The calculator prices a job from four inputs and its constants, and reproduces all 121 quoted prices in
   the job sheet exactly. Its hours: 5.5 per cabinet (material/quote-calculator.md:L16),
   1.5 per worktop metre (material/quote-calculator.md:L17), 16
   fixed (material/quote-calculator.md:L18); at £32 an hour (material/quote-calculator.md:L19), plus
   35% (material/quote-calculator.md:L20).
2. On the 50 jobs with timesheets (material/jobs.csv, `actual_labour_hours`), jobs took a median **1.33 times**
   the calculator's hours; a quarter took under 1.25 times, a quarter over 1.42 times.
3. Multiply the three hours constants by 1.33 and price each job again. For the 32 kitchens signed off
   in the year to March 2026 (`fit_end`), the prices add up to £55,380 more; with 1.25 or
   1.42 instead, £41,000 or £69,700.
4. That is a median price rise of **14%** a kitchen. On all 50 jobs, the margin actually made on
   cost would have been a median 32% instead of 16%; the aim is 35%.

## What it assumes

- The same customers would have bought at the higher prices. They might not: 22 of the 62 lost
  jobs were lost on price (`lost_reason`).
- The timesheets are right. They count workshop and fitting hours only, so office time is
  not in the cost, and the real shortfall is larger (material/jobs.md:L19).
- Materials are left as they are. Supplier bills ran a median 1.05 times the calculator's materials
  (material/jobs.csv, `actual_materials`): a smaller gap, not counted here.

## What would change it

- Office and design hours on the timesheets would raise it.
- Cutting the hours, rather than raising prices, would give the same margin without the price risk.

## What it does not say

Whether to raise prices, cut hours or both, or which jobs overrun and why. That is the next question.

