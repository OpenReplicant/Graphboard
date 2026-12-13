# Mapping a business

What we map is how the business works: who does what, with what, how they choose, and why and how well. The
useful findings are in the links between these: a step nobody owns, a goal nothing measures, one person on every
step, something typed twice.

## Types and relations

Each type and relation names its term from the catalog in `pack.yaml`; how those match BPMN, Valueflows, DMN, OCEL and
BMM is in `ontology/mappings.ttl`.

| Type | Means | Relations and fields |
| --- | --- | --- |
| organisation | the business, or one it deals with (a supplier, a partner) | `description` |
| unit | a team or department | `unitOf` |
| role | a job, not a person | `roleIn` |
| person | someone, only as far as the work needs | `holds` (role), `memberOf` (unit) |
| resource | a tool, system, equipment, material, money, information, or a need | `kind`: system, equipment, material, money, information, need; `providedBy` (an organisation) |
| process | a way of getting something done, end to end | `ownedBy`, `serves` (goal) |
| activity | a step | `partOf`, `flowsTo`, `performedBy`, `uses`, `produces`, `makes` (a decision); `kind`: startEvent, task, userTask, manualTask, sendTask, receiveTask, serviceTask, exclusiveGateway, endEvent |
| document | a form, quote, job sheet, invoice | |
| decision | a choice made the same way each time | `question`, `logic`, `serves` |
| measure | a number worth watching | `measures`, `serves`, `value`, `target`, `unit`, `better` |
| goal | what the owner wants | `goalOf`, `target` |
| policy | a rule or limit they keep: what must not change, what they won't do | `governs` (what it limits) |
| event | something that happened, from their records | `occurrenceOf` (an activity), `concerns` |

A possible new tool is a resource with `status: candidate` and `fills:` a resource of kind `need`.

## What to look for

- **The work, in order:** from first contact to getting paid. Each step: who does it, what they use, what they
  write down. Hand-overs between people are where work waits.
- **Typed twice, or kept in someone's head:** the same facts in two tools, or a step only one person can do.
- **Choices:** how a price, a date or a priority is decided, and by whom.
- **Numbers:** time between steps, money lost, rework. Work them out with a script from their exports; do not
  estimate them in the board. A measure's `value` and `target` are bare numbers, and `unit` says what of: `GBP`,
  `% of fitted jobs`, `working days`. A figure someone only guessed goes in the description, with their quote.
- **What they want:** the owner's goals in their words (goals), and what must not change (policies). A policy
  limits any fix you might suggest, so link it to what it `governs`.

## What ifs worth offering

- **Costing:** the price is set from estimates (hours, materials, waste); the records show what jobs took.
  What would correcting the estimates have earned?
- **Speed:** quotes, replies or invoices that wait, against what was won, lost or paid late. Say what the
  figure assumes about customers, and give the range.
- **Rework:** what remakes or return visits cost, and what stopping the main cause would save.
- **Retyping:** hours a year spent typing the same facts twice, at what an hour costs them.

## The board's views

"Process" draws activities in order, one lane for the role in a step's first `performedBy`. "Tools and data"
draws what each step `uses` and `produces`, and what `measures` it.

## Prospecting (public sources)

**United States, California.** Private firms publish no accounts: size and money come from signals and stated
industry figures, never from a guess written as fact.

- **The firm's site:** services, service area, process or "how we work" page (promised estimate times,
  deposits, financing), team or About page, gallery size, the tools they name (a client portal, financing
  partners, job management software such as Buildertrend, JobTread, CoConstruct or Houzz Pro).
- **CSLB licence lookup** (contractors, cslb.ca.gov): licence class, issue date (years in business), status,
  bond, workers' compensation (a policy, rather than an exemption, means employees), complaints and disciplinary
  actions.
- **California Secretary of State business search** (bizfile.sos.ca.gov): entity type and date formed. Often
  needs JavaScript; skip it if `fetch` cannot read it.
- **Reviews:** Yelp, Houzz, Google, BBB, Angi. Count a year's reviews (a rough size signal), and look for
  waiting for a quote or a callback, schedule slips, change orders and the final bill, the crew not showing.
- **Job ads** (their site, Indeed, LinkedIn): office or project-coordinator roles suggest admin overload.
- **Industry figures:** cite the source and its year, and keep them as ranges: remodelers' gross margin, lead to
  estimate times, close rates.

**No niche is chosen yet.** Kitchen and bath remodelers are an example only (they match the Fernhill sample):
job-based, a quote on every job, and the same leaks (slow quotes, labour under-costed, change orders not billed,
schedule slips).
