# Algorithms

PULSE's scores are independent, documented estimates. They are not WHOOP's or Bevel's scores, are
not clinically validated, and are not medical advice. Every derived value carries an algorithm
version, sources, coverage, confidence and limitations.

## Conventions

- "Baseline" = the user's own previous days, never population norms, and never including the day scored.
- Robust statistics: centre = median; spread = 1.4826 × MAD, with a per-metric floor.
- Missing inputs are removed and the remaining weights renormalised. They are never scored as bad.

## HRV — `hrv/1`

Task Force of ESC/NASPE (1996), *Circulation* 93:1043.

1. Reject intervals outside 300–2000 ms, and any that differ > 20 % from the median of the 5
   neighbours on either side (within the same recording).
2. RMSSD = √mean((RRᵢ₊₁ − RRᵢ)²) over pairs where both intervals are valid **and adjacent in the same
   recording**. Never across a gap, a rejected beat or two recordings. Chunks with the same
   `recordingID` and consecutive `sequence` are one recording.
3. SDNN = sample standard deviation of valid intervals in the window. RMSSD and SDNN are separate metrics.
4. Window: 5 min. Usable if ≥ 120 valid pairs and artifact fraction ≤ 20 %.
5. Overnight HRV = median of usable windows inside the main sleep; needs ≥ 3 windows. Reported SDNN is
   the median of window SDNNs.
6. A morning reading is a single 60 s–5 min session (≥ 45 valid pairs), tagged as such and never
   placed on the same baseline as overnight values.

Imported SDNN/RMSSD from Apple Health is used as reported (daily mean per source). Values that are not finite and
positive are discarded. RMSSD, SDNN and morning RMSSD are three metrics with three baselines.

## Resting heart rate — `rhr/1`

Imported value if available from the preferred source. Otherwise: lowest 30-minute rolling mean of
minute averages during main sleep (≥ 20 of 30 minutes present, ≥ 3 h of sleep heart rate). Without
sleep data no estimate is made; quiet sitting is not resting heart rate.

## Baselines — `baseline/1`

Window: previous 60 days, same source. HRV is analysed as ln(RMSSD) (Plews et al. 2013, *Sports Med*
43:773) and displayed back-transformed. Range = centre ± 1 spread. Minimum 7 values → low confidence,
14 → medium, 28 → high; below 7 → `calibrating(have, need: 7)`. At least 3 of the values must fall in the last 14 days.
Spread floors: ln RMSSD 0.05; ln SDNN 0.05; RHR 1.5 bpm; TRIMP max(15, 15 % of centre). History for a source comes from
`DailySummary.sourceValues`, so switching devices uses whatever that device already recorded.

## Recovery — `recovery/1`

| Input | Weight | z (positive = better) |
|---|---|---|
| HRV: first of overnight RMSSD, morning RMSSD, SDNN that has an established baseline of its own | 0.45 | (ln x − centre)/spread |
| Resting heart rate | 0.20 | −(x − centre)/spread |
| Sleep sufficiency | 0.20 | (sufficiency − 0.90)/0.10 |
| Sleep consistency | 0.05 | (consistency − 75)/15 |
| Yesterday's TRIMP against the 28 days before yesterday (≥ 7 scored) | 0.10 | −(trimp − centre)/spread, capped at +0.5 |

z clamped to ±2.5. Z = Σwz/Σw. Score = f(Z) = 100/(1 + e^(−(0.55 + 1.15·Z))) — a day exactly at baseline
scores f(0) ≈ 63.4. Requires HRV **or** RHR with an established baseline; otherwise unavailable with the reason.
Bands: < 40 low, 40–66 moderate, ≥ 67 high. Contribution points for input i are
(wᵢzᵢ/Σw)·(f(Z) − f(0))/Z, with f′(0) in place of the quotient when |Z| < 1e−6; f(0) + Σpoints = score exactly. Round only for display. Confidence = min(baseline confidence, high if ≥ 80 % of weight present,
medium ≥ 55 %, else low).

## Strain — `strain/1`

Banister TRIMP (1991; coefficients from Morton et al. 1990): per minute, x = (HR − rest)/(max − rest),
TRIMP += x · a·e^(b·x); a,b = 0.64,1.92 (male), 0.86,1.67 (female), and the mean of the two curves if
unspecified. Minutes with x < 0.30 (below ACSM "light") add nothing, so ordinary life does not
accumulate load. Buckets present cover at most their own minute: gaps add nothing and reduce coverage.
Score = 100·(1 − e^(−TRIMP/150)).
Maximum HR: user's value, else 208 − 0.7·age (Tanaka et al. 2001), labelled estimated. Without either,
or without a resting value (measured, baseline or manual; no silent default), unavailable.
Zones 1–5 start at 50/60/70/80/90 % of heart-rate reserve (Karvonen).
Coverage < 25 % of the elapsed day with no workout covered → unavailable. A workout with no heart rate is
listed as a limitation, not guessed. Strength volume is reported separately and never folded into strain.

## Training load — `load/1`

EWMA of daily TRIMP, 7- and 28-day time constants. Days without strain are skipped (not zero); needs ≥ 14 scored days.
Target range: centre on chronic TRIMP × (0.6 low / 1.0 moderate / 1.25 high recovery), ±20 %, on the 0–100 scale.
The acute:chronic ratio is not used to predict injury (Impellizzeri et al. 2020).

## Sleep — `sleep/1`

Need = goal + min(60, debt₍D−1₎/7) + min(30, 0.3·strain score₍D−1₎) minutes; it depends only on earlier days, so a poor
night never raises its own target. Sufficiency = min(1, main sleep/need) and is fixed at waking. Closing debt₍D₎ = Σ over 14 days of max(0, goal − asleep −
naps)·0.9^age including D, with nights lacking data skipped and reported. Efficiency only when time in bed is known.
Consistency = 100·e^(−SD/60) where SD is the mean of the circular SDs (minutes) of bedtime and wake time, on the clock where each happened, over the last 14
nights (≥ 5). Score = 100·(0.70·sufficiency + 0.15·consistency/100 + 0.15·efficiency), all as fractions, renormalised for missing parts, clamped 0–100.
In-bed-only imports have no known sleep duration and give no score. Naps are reported (`napMinutes`) even when main sleep is missing.
Stages are shown only when a source supplied them.

## Stress — `stress/1`

15-minute windows while awake. Excluded: workouts and 30 min after, step-active intervals, x > 0.30 HRR, windows with < 8 min of HR.
Level = 100·clamp((HR − rest − 5)/(35))·0.6 + 0.4·100·clamp(1 − RMSSD/baselineRMSSD) where RR exists; HR alone otherwise
(then confidence is at most low). Needs ≥ 2 h of scored windows. It is physiological arousal, not emotion.

## Energy — `energy/1`

Start = 0.5·recovery + 0.35·100·sufficiency + 0.15·yesterday's closing level (renormalised). Later naps recharge but never change the start. Drain: 2.5/h awake baseline + 0.45 per TRIMP.
Recharge: naps 12/h. Needs sleep or recovery. Displayed to the nearest 5.

## Habit associations — `insight/1`

Habit on day D vs outcome on D+1 (evening questions) or D (morning questions). Two groups (yes/no, or above/below the personal median
for numeric answers). Requires ≥ 5 days per group and ≥ 14 in total. Effect = difference in means with a Welch 95 % interval;
Hedges' g for size; Benjamini–Hochberg at q = 0.10 across all tested pairs. Reports group sizes, missing days and
habits that co-occur (|φ| ≥ 0.4) as possible confounders. Wording is always "associated with".

## Strength

e1RM = mean of Epley and Brzycki for 1–10 reps (1 rep = the weight itself); none above 10 reps. Volume = Σ reps × load over completed working sets; warm-ups
are excluded. Secondary muscles count 0.5 set.
