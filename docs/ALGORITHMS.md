# Pulse metrics, version 1

These are independent wellness estimates. No clinical validation or equivalence to a commercial score is implied.
The publications below describe individual methods. Pulse chose the filters, thresholds, windows, combinations,
confidence rules, coaching rules and score scales unless a source is identified for that detail. The tests
verify arithmetic and software behavior. They cannot establish clinical validity or predict an individual's response.

## Inputs and outputs

`DailyMetricsEngine.summarize(_:history:)` takes one resolved `DayInputs` and ascending earlier summaries,
one per day. The last 60 days suffice. The caller resolves source priority, duplicate samples, time zones
and day ownership before scoring. Dates are absolute instants. Day intervals are half open and can vary in length.
Elapsed coverage ends at the earlier of `asOf` and day end. The caller must restrict pre-aggregated quantities
and single-session readings to data already available at that instant. A quantity has no timestamp left to filter.

- A score is a `Derived` value with an algorithm ID, unique sources, calculation time, coverage, confidence
  and limitations, or a typed reason for its absence. Examples include calibration, missing vitals, incomplete
  profile, insufficient coverage and a day still in progress. An absent scalar has no dictionary entry.
- `values` and `valueSources` carry the selected scalar and its source. `sourceValues` also retains valid
  alternatives for later comparisons. Calculated composites use `.derived`. Sensor-specific estimates
  retain the sensor's ID. The scalar dictionaries have no separate provenance field in PulseCore.
- Preserve PulseCore units, including bpm, milliseconds, breaths/min, °C, kg, kcal, mL/kg/min, counts,
  fractions for oxygen saturation and sleep efficiency, minutes for sleep duration, naps, debt and workouts,
  and 0–100 for scores and consistency. Training load in the scalar map is daily TRIMP. Acute and chronic
  load are separate fields. Strength volume uses kg × reps.
- Ignore empty aggregates, nonfinite scalars, magnitudes ≥ 10¹², invalid fractions, negative counts or
  durations, nonpositive vital rates or HRV, and heart rates outside (0, 1000) bpm. Temperature can be signed.
  Measured low exertion may yield zero TRIMP. A day with no recording cannot.
- Heart rate uses ascending, non-overlapping per-minute averages, duration weighted, each covering at most
  its own minute. Workout minutes sum the elapsed part of each supplied workout less the union of its pauses.
  With no workouts, the resolved exercise-minutes quantity can supply this scalar. Overlapping workout
  records must be reconciled upstream. Empty strength and nap logs do not create zeros in the scalar map.
- Unless specified otherwise, confidence from coverage is high at ≥ 80%, medium at ≥ 55%, low below.
  Coverage is the share of relevant inputs present for each model. It is not an accuracy probability.

## Where a day begins

A day is named after the calendar date, but it does not begin at midnight. Day D begins when the night that ends on D begins, and it
lasts until the next night begins. A workout at 00:30 before going to bed counts for the evening it belongs to. A night, and the heart
rate and HRV measured in it, counts for the day the person wakes up on. Pulse knows a night only when it is over, so the change
appears after waking.

- **Which night.** Of the sessions chosen by source priority that are not naps, the longest with at least 90 minutes asleep that ends on
  the calendar date D. It has to begin between noon on D−1 and noon on D, or between 19 hours before and 5 hours after the usual wake
  time. Time in bed counts only if the source has no stages at all.
- **Its beginning** is the first stage asleep, rounded down to the minute. If an earlier session of at least 90 minutes ends at most two hours
  before, the night begins with that one.
- **No night, or not yet.** D begins three hours before the usual wake time in the profile, at 04:00 with the default of 07:00. A night that
  arrives later moves the beginning, and both days are calculated again.
- A reading that covers a span and is not a total, such as Apple's resting heart rate for a calendar day, belongs to the day that
  contains its middle, or to the one it starts in if it covers more than two days. Hourly totals belong to the day in which the hour begins, so steps in the hour of falling asleep can count for either day.

The formulas below take the interval of a day as given and did not change with this rule. The numbers are choices, not findings.
`DayStartsTests` and `DayBoundaryTests` check the rule, among others for night shifts, travel, naps and nights in two parts.

## Beat intervals and resting heart rate

### HRV (`hrv/1`)

Use a single source per analysis. Sort runs by start. A chunk continues the last only with the same recording ID,
sequence incremented by one and boundary timestamps within 1.1 ms (storage rounding). A break resets adjacency
and the local filter. Only intervals in [300, 2000] ms are candidates. Compare to the median of in-range
neighbours among the five positions on each side in the same stretch, excluding the candidate. Reject a difference
greater than 20% of that median. With no neighbours only the range filter applies. Never interpolate a rejected beat.

RMSSD in ms is the square root of the mean squared difference over adjacent valid pairs. A rejected beat,
gap, new recording, excluded span or window boundary breaks a pair. SDNN in ms is the sample standard deviation
of valid intervals (denominator n − 1). Online moments avoid subtracting nearly equal sums of squares.
Default usability requires ≥ 120 pairs and rejected beats / included beats ≤ 0.20.

- Overnight, use complete, non-overlapping five-minute windows anchored to main session start. Keep whole
  intervals within a window and exclude explicit awake and in-bed stages. Require at least three usable windows.
  Report medians of window RMSSD and SDNN separately, sum valid pairs and average usable-window artifact fractions.
- A morning session spans 60–300 seconds, one recording ID and at least 45 valid pairs. Store its RMSSD under
  `hrvMorning`. Never substitute this value for overnight RMSSD or SDNN.
- Prefer each resolved imported daily quantity (mean per source, supplied upstream). Computed overnight readings
  fill missing sensor results. Separate measurement techniques can still disagree even within one device.

Definitions follow the [ESC/NASPE Task Force, 1996, Circulation 93, 1043–1065](https://pubmed.ncbi.nlm.nih.gov/8598068/).
The local artifact rule and short-session thresholds are engineering choices.
`knownDifferencesAndSampleDeviation` uses 1000, 1050, 950 ms. Its RMSSD is √6250 and SDNN is 50.
The boundary tests split real pairs across chunks, remove ectopic and invalid beats and enforce window counts.

### Resting heart rate (`rhr/1`)

Prefer the resolved resting reading. Otherwise take the lowest 30-minute rolling mean over the main sleep,
requiring 180 distinct measured sleep minutes in total and at least 20 in a qualifying 30-minute span.
Use only asleep stages when stages exist. Missing minutes have no weight. Sitting quietly and a profile setting
cannot create a measured daily resting value. `rollingSleepHeartRate` checks a 20-minute low plateau with
ten missing minutes and failure one minute below the three-hour minimum.

## Personal baselines (`baseline/1`)

Use the previous 60 civil days, excluding the scored day, with one valid value per day from the same source.
Read historical alternatives before the selected-value fallback. Without a current reading, the most recently
selected source can still supply a reference range. Require ≥ 7 observations, including ≥ 3 in the preceding
14 days. Otherwise return the count and its unmet threshold. Confidence is low for 7–13, medium for 14–27
and high from 28. Coverage is count divided by window length.

Transform RMSSD, morning RMSSD and SDNN separately by natural log. On the analysis scale use the median m,
MAD = median(|x − m|), and s = max(1.4826 × MAD, floor). Display m and m ± s, exponentiating all three for HRV.
Calculate z = (x − m)/s on the analysis scale. The log transformation gives a ratio-based comparison.
For background on variation in training-related HRV see [Plews et al., 2013, Sports Medicine](https://doi.org/10.1007/s40279-013-0071-8).

| Metric | Minimum spread |
| --- | --- |
| Each log HRV measure | 0.05 |
| Resting heart rate | 1.5 bpm |
| Respiratory rate | 0.5 breaths/min |
| Wrist temperature | 0.1 °C |
| Steps | 500 steps |
| Main sleep duration | 15 minutes |
| Daily TRIMP, previous 28 days | greater of 15 and 15% of m |
| Other metrics requested directly | 1 display unit |

`calibrationAndSourceSwitch` checks six versus seven observations, recency, expiration and a previously
unselected sensor. `alternateVitalsHaveTheirOwnBaselines` tests the auxiliary ranges and morning HRV priority.

## Recovery (`recovery/1`)

At least one HRV measure or resting heart rate with its own established baseline is required. Choose the first
eligible HRV measure in order of overnight RMSSD, morning RMSSD, SDNN. Omit unavailable terms.

| Input | Weight | Signed standardized term |
| --- | ---: | --- |
| Selected HRV | 0.45 | z |
| Resting heart rate | 0.20 | −z |
| Main sleep sufficiency, fraction | 0.20 | (sufficiency − 0.90)/0.10 |
| Sleep consistency, points | 0.05 | (consistency − 75)/15 |
| Yesterday's TRIMP vs 28 days before yesterday | 0.10 | min(0.5, −z) |

Clamp each term to ±2.5. Let W be the present weight, uᵢ = wᵢ zᵢ / W and Z = Σuᵢ.
The score is f(Z) = 100/(1 + exp(−(0.55 + 1.15 Z))). Neutral f(0) ≈ 63.41356.
Below 40 is low, 40 to below 67 moderate, 67 and above high. Contribution points are
uᵢ × (f(Z) − f(0))/Z. For |Z| < 10⁻⁶ use f′(0) = 1.15 f(0) (1 − f(0)/100). Assign the floating-point
residual to the largest absolute term and store neutral plus the sum of contributions. Coverage is W.
Confidence is the minimum of the weight-based level and contributing baseline levels.

`neutralAndExactContributions` verifies neutrality with missing optional terms and exact point reconciliation.
`trainingLoadUsesEarlierDaysAndCapsTheBonus` checks a seven-day reference excluding yesterday.

## Heart-rate zones and strain (`strain/1`)

Use today's measured resting rate, its baseline center, then a manual profile value in that order.
Maximum is manual or estimated as 208 − 0.7 × age in fractional years using 365.2425 days/year.
The estimate comes from healthy-adult population data and can be inaccurate for an individual
([Tanaka, Monahan and Seals, 2001, JACC](https://doi.org/10.1016/S0735-1097(00)01054-8)).
Require both rates and maximum > rest. For reserve fraction x = (HR − rest)/(maximum − rest),
zones 1 through 5 start inclusively at 50%, 60%, 70%, 80% and 90%. Below zone 1 there is no zone.
The reserve method follows [Karvonen, Kentala and Mustala, 1957, Annales Medicinae Experimentalis et Biologiae Fenniae](https://pubmed.ncbi.nlm.nih.gov/13470504/).
The five boundaries are Pulse choices.

For each covered bucket clip x to [0, 1]. Below 0.30 add no impulse. Otherwise add
covered minutes × x × a × exp(b × x). For male use (0.64, 1.92), female (0.86, 1.67), unspecified the
arithmetic mean of the two resulting curves. The coefficients are reported together by
[Shaw et al., 2020, Frontiers in Physiology](https://doi.org/10.3389/fphys.2020.00480).
Pulse applies the curve minute by minute with its own activity cutoff. This differs from applying
a single curve to session-average heart rate. Score = 100 × (1 − exp(−TRIMP/150)).

Daily coverage is measured seconds / elapsed seconds. Below 25% require some active workout time with recorded HR.
Flag uncovered workouts and estimated maximums. Cap confidence at medium for an age estimate. Daily exertion
includes recorded life outside workouts. For a single workout the caller supplies session buckets.
Subtract overlapping pauses only once. Live accumulation and completed workouts use the same duration-weighted
mean, measured peak, zone seconds and impulse. A partial-minute pause cannot locate the exact peak within the bucket.
Strength volume is separate. `banisterAndThreshold`, `zoneBoundariesAndAge`, `elapsedDayAndWorkoutCoverage` and
`liveMatchesCompletedAndPausesAreUnited` check independent exponential values, boundaries, gaps and pauses.

## Training load (`load/1`)

Use up to 60 preceding days and today so far. Require 14 scored days. Seed each exponentially weighted mean with
the oldest valid daily TRIMP. For each further observed value x, update y ← (1 − α)y + αx,
where α = 1 − exp(−1/τ), τ = 7 observed days for acute and 28 for chronic. Skip missing days without advancing
the recurrence. A partial day's reading can change these estimates. Multiply chronic TRIMP by 0.6 for low,
1.0 for moderate or 1.25 for high recovery. Without recovery, retain the unadjusted chronic value with low confidence.
Convert to strain and take ±20% of this center on the score scale, capped at 100. Coverage is scored days / 61,
confidence also capped by recovery. No injury forecast is made. See
[Impellizzeri et al., 2020, International Journal of Sports Physiology and Performance](https://doi.org/10.1123/ijspp.2019-0864).
`loadSkipsMissingDays` checks the 14-day gate and the constant-series invariant across a missing day.

## Sleep and planning (`sleep/1`)

Use the longest completed non-nap session by measured sleep, breaking ties by span. Attribute it to the wake day.
Count reported asleep stages or manual duration less reported awake minutes. In-bed-only imports give no
duration or score. Stage breakdowns require an explicit sleep stage. Report completed naps separately even
on a nap-only day. Use the session's recorded zone, falling back to the day's zone. One session has just
one zone identifier, so mid-session changes of region cannot be reconstructed.

- Need on D in minutes = sleep goal + min(60, debt through D−1 / 7) + min(30, 0.3 × strain score on D−1).
  Omit unknown adjustments. Sufficiency is min(1, main minutes / need) and stays fixed after waking.
- Closing debt through D is the sum over ages 0…13 of max(0, goal − main minutes − nap minutes) × 0.9^age.
  Skip missing main nights, expose the missing count and return no debt if all are missing. The current goal
  is applied consistently throughout the window.
- For ≥ 5 of the most recent 14 civil nights including D, convert each saved local bedtime and wake time
  to angle θ = minutes × π/720. Circular SD in minutes is (720/π)√(−2 ln R), with R the magnitude of the
  mean unit vector clamped to [machine epsilon, 1]. Average the two SDs to get S. Consistency is
  100 × exp(−(S/85)²). At 15, 30, 45, 60 and 90 minutes this gives about 97, 88, 76, 61 and 33.
- Efficiency = asleep / known time in bed, capped at 1. Score is 100 times the weighted mean of sufficiency
  (0.70), consistency / 100 (0.15) and efficiency (0.15), omitting unavailable terms. Coverage is present weight.
  Confidence is capped at low for manual entries and estimated nights, and medium when some nights are missing.
- Suggested bedtime subtracts need plus an awake-time buffer from the chosen wake instant. For the last
  14 available positive efficiencies before that instant, use median e and buffer min(90, need × (1/e − 1))
  minutes. Without efficiency use 15 minutes. This proxy includes awakenings and cannot isolate sleep latency.

`sleepNeedDebtAndBedtime` checks a two-day gap, a nap, an independent target and both buffers.
`consistencyAcrossMidnightAndTravel` uses alternating clock times 15 minutes either side of midnight across zones.
`napOnlyAndInBedOnly` protects missing duration.

### Nights estimated from heart rate (`sleep-estimate/1`)

Only for a night that no source recorded as sleep. A reasoned rule, not a validated method: calm heart rate while lying awake
looks like sleep. It gives times, never stages. `SleepSuggestion` holds it, `RollupCoordinator` applies it.

- Take minute averages of one source from 13 hours before to 9 hours after the usual wake time (default 07:00). Smooth with a median
  over eleven minutes. Fewer than 180 minutes give nothing.
- Calm means at most 1.17 × the lower of the tenth percentile in that window and the usual resting heart rate, if known.
  A stretch ends after more than 25 restless or unrecorded minutes in a row, and needs at least 75% calm minutes.
- Each edge of a stretch moves inwards to the first calm minute followed by 45 minutes of which 75% are calm and recorded, so that a quiet moment
  after getting up does not count. For the edges, calm also means below the middle between the medians of the stretch and of all
  other minutes in the window, but at least 1.05 × the median of the stretch.
- The night is the longest stretch of at least three hours that ends on that calendar day and lies at least half between 10 hours
  before and 3 hours after the usual wake time. Stretches of at least 90 minutes next to it, at most 60 minutes apart and
  beginning within those hours, belong to it. The time between them counts as awake if at least half of it was recorded, and
  otherwise as unknown, neither asleep nor awake.
- Used without asking only if at least 5 of the 30 minutes before it and 30 of the 60 minutes after it were recorded, so that
  falling asleep and waking up were both seen, and at least 75% of the night itself. Having the app open from 5 minutes before to
  60 minutes after its end replaces the 30 minutes. If one of these is missing, the longest stretch is only offered under Add sleep.
- Looked for in the last seven days, not before three hours ahead of the usual wake time, and replaced when it moves by five minutes or more.
- Never ranked. At least 90 minutes of sleep recorded by any source, or a night of any length entered by the user, take its place if they
  end on that calendar day or overlap it, however late they arrive. Naps and time in bed without sleep do not. An estimate the
  user removes does not come back.

`SleepEstimateRuleTests` checks each condition and compares simulated nights: half of all times are within 20 minutes, 90%
within 60. Simulated nights prove the arithmetic, not the accuracy on a person. `SleepEstimateTests` follows one from readings to scores.

## Stress (`stress/1`)

Partition elapsed time into complete 15-minute windows from day start. Exclude windows touching sleep or
time in bed, workouts through 30 minutes after their end, supplied step-active intervals, or any minute above
30% HR reserve. Require eight measured HR minutes per remaining window and eight scored windows overall.
Activity exclusion counts whole awake windows removed for movement. Coverage is scored / complete windows.

Let H = 100 × clamp((mean HR − rest − 5)/35, 0, 1). With usable daytime intervals (same pair and artifact
thresholds as overnight, evaluated across the window) and the same source's overnight RMSSD baseline B,
level = 0.6 H + 40 × clamp(1 − RMSSD/B, 0, 1). Otherwise use H alone and cap confidence at low.
With full RR support, confidence uses measured HR seconds in scored windows / elapsed seconds.
Average the equal-length windows. Below 33 is low, 33 to below 67 moderate, otherwise high.
This estimates physiological arousal. Movement, sensor fit and the difference between daytime and sleep HRV
can affect it. It cannot identify emotion. `stressExclusions` and `overnightVitalsAndSameSourceDaytimeRR`
verify exclusion counts and both scoring paths.

## Energy (`energy/1`)

Start with the weighted mean of recovery (0.50), 100 × sleep sufficiency (0.35) and yesterday's closing level
(0.15), omitting missing inputs. Require sleep or recovery. Coverage is the available starting weight.
Confidence is capped at medium and by starting and strain confidence. Without strain confidence use low.

From waking, or day start if wake time is unknown, integrate to the elapsed cutoff in at most minute steps.
Deduct 2.0 points per awake hour and 0.20 per recorded awake TRIMP when zones are available. Ignore gaps in HR
for the exertion component. Exclude the union of sleep and in-bed intervals from awake drain. Later completed
naps add 12 points per hour asleep, spread over the nap. Clamp each step to [0, 100] and round displayed levels
to five. Contributions describe the unrounded components before clipping. This is a heuristic estimate with
no measured physiological energy unit. Pulse selected the drain and consistency constants after simulated-day
checks. `energyDrainsAndNapsRecharge` checks an 80-point start, eleven awake hours, a nap and a measured workout.
`unfinishedDayDefersMissingJudgments` checks future data exclusion.

## Habit associations (`insight/1`)

Analyze each enabled non-text question against each requested outcome. Use the latest answer per question/day.
Compare morning answers on D with outcomes on D and evening answers with D+1. For numeric, rating and
clock-minute answers split strictly above vs below the personal median. Exclude ties. Clock minutes are
linear here, which may obscure patterns around midnight. Missing days cover the first supplied answer or
summary through the last summary less any lag, excluding matched pairs. Expose group sizes, remaining
counts and means. Require five per group and 14 matched days overall. Earlier results are `notEnoughYet`.

For yes/high group 1 minus no/low group 0, difference Δ = mean₁ − mean₀. With vᵢ = sample varianceᵢ / nᵢ,
SE = √(v₁ + v₀), ν = (v₁ + v₀)² / Σ(vᵢ²/(nᵢ − 1)). The 95% interval is Δ ± t(0.975,ν) SE.
Use two-sided Student tails Iₓ(ν/2, 1/2), x = ν/(ν + t²), via the
[NIST incomplete beta continued fraction](https://dlmf.nist.gov/8.17#v), and invert by bisection.
For k = n₁ + n₀ − 2, pooled SD = √(Σ(nᵢ − 1)sᵢ² / k).
Hedges' g uses the approximation (1 − 3/(4k − 1)) Δ / pooled SD.

Adjust across all count-eligible pairs together. Sort p ascending and take reverse cumulative minima of
min(1, pᵢ × number of tests / one-based rank). If both groups are constant, SE and pooled SD vanish.
Return no interval, p or g, count the pair conservatively as p = 1 for adjustment and mark it inconclusive.
Only adjusted p ≤ 0.10 yields a `finding`. All other tested pairs are `inconclusive`. Report other habits
with absolute binary phi ≥ 0.4 on shared matched answer days. For a two-by-two table a,b,c,d,
phi = (ad − bc)/√((a+b)(c+d)(a+c)(b+d)). Ignore an undefined denominator. This is a warning about
co-occurrence, without statistical adjustment for confounding. Small samples, repeated observations,
serial dependence, selective logging and testing many related hypotheses can make associations misleading.
No causal conclusion follows.

- [Welch, 1947, Biometrika](https://doi.org/10.1093/biomet/34.1-2.28)
- [Hedges, 1981, Journal of Educational Statistics](https://doi.org/10.3102/10769986006002107)
- [Benjamini and Hochberg, 1995, Journal of the Royal Statistical Society B](https://doi.org/10.1111/j.2517-6161.1995.tb02031.x)

`statisticsReferenceValues` checks Student quantiles, interval, p, g and adjusted ranks. The association tests
check lag, inverse co-occurrence, counts, constant outcomes and a raw p below 0.10 that fails after adjustment.

## Strength

Use completed working sets with positive reps. External volume is Σ reps × kg. Bodyweight work has no
external kg and can count toward sets and rep records. Per ISO week in the supplied zone, primary muscles
receive full set and volume credit, secondary muscles half, each muscle counted at most once per set.
These attributions are heuristic. Summing across muscles can exceed physical volume.

At one rep e1RM equals the lifted weight. For 2–10 reps r, average Epley w(1 + r/30) and Brzycki
36w/(37 − r). Return no estimate otherwise or without positive load. Published examples include
[Whittal et al., 2020, Frontiers in Sports and Active Living](https://doi.org/10.3389/fspor.2020.560288)
(Epley, rounded coefficient) and [Oberhofer et al., 2021, Sports](https://doi.org/10.3390/sports9090118)
(Brzycki). The average and rep cutoff are product choices. These estimates depend on effort and exercise.

Order by completion time, exercise position, set position and stable ID. Keep strict per-exercise improvements in
load, e1RM, reps at a load and session volume at the final set of each exercise/workout. Initial benchmarks
have no previous value. Previous performance is the latest matching session before the cutoff, with optional
current-workout exclusion. Double progression uses the latest working load. Repeat at RPE ≥ 9 or RIR ≤ 1
on any matching set. Otherwise add one rep to the shortest set until all reach the range ceiling, then add
the chosen increment and return to the lower bound. Unloaded work at the ceiling repeats. Defaults are 8–12
reps and 2.5 kg. `e1rmAndMuscleVolumes` and `chronologicalRecordsAndOverload` check exact ten-rep agreement,
set eligibility, half credit, out-of-order history, records and effort overrides.

## Skiing and snowboarding

`SnowAnalysis` finds runs and lifts in the altitude of a route. The same calculation serves the running workout, its end, a
trimmed one and an imported one.

1. Average the altitude over 8 s on each side of a point, never across a gap in the signal.
2. A high and the next low count when they are at least 25 m apart. A descent is a run. Stops and small rises do not split it.
3. A rise at 1 m/s or more along the ground is a lift. A slower one is a walk uphill.
4. Seconds slower than 0.5 m/s are standing and do not count as time downhill.
5. Top speed is the highest held for 3 to 10 s, below 45 m/s.

Distance, descent and speed count downhill only. What happened during a gap in the signal separates runs and adds nothing.

## Steps and cadence

Steps come from the iPhone's pedometer over the time without pauses. Cadence is steps divided by active minutes. Without
permission, or later than seven days, both are missing.

## Coaching and reports

Recommendations carry the rule, stable kind ID and dated evidence. Keep at most five in descending priority.
Combine unusual vital changes (|z| ≥ 2 for any HRV measure, resting heart rate, breathing rate or wrist temperature)
into one neutral note. Suppress training and target prompts on these days. Low recovery suggests easing effort.
High recovery can support keeping the plan. Explain the largest absolute change in contribution points shared
with yesterday, falling back to today's strongest term. Other rules address unavailable recovery, debt ≥ 60 minutes,
a future suggested bedtime, heart rate coverage below 55% and an available load target. Pass the local zone
for bedtime display, otherwise GMT is used. No rule identifies a disease or prescribes treatment.

The app shows these in priority order after moving up the kinds that match the user's goals (`Coach.recommendations`).
Goals change the order only, never whether a rule applies.

Reports use ISO Monday–Sunday weeks and full calendar months with the immediately preceding week or month.
For each scalar, show means and observed-day counts. Only show the difference when at least half of each
period has data for that metric. Each day shows available metrics and recorded HR coverage when available.
Highlights are the highest observed recovery, main duration, steps and strength volume. An ongoing period
can still change. `coachingEvidencePrioritiesAndLanguage` and `reportsRespectCalendarAndCounts` check evidence,
copy, ranking, leap February, missing days and comparison gates.

## Reproducing the checks

From `Packages/PulseMetrics`, run `swift build`, `swift test` and `swift test -c release --filter fullDayPerformance`.
The benchmark averages 20 rollups with 1,440 minute buckets and 60 days of history. It does not time database
access or raw RR processing. The seeded integration test also checks finite serializable summaries, deterministic
recomputation and bounded scores. All production calculations are synchronous with time supplied by the caller.
