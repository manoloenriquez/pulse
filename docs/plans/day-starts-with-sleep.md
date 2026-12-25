# The day starts with sleep, not at midnight

**Problem.** Every score resets at midnight. A workout at 00:30 counts for a day that has not begun for the person doing it.

**Wanted.** Yesterday stays "Today" until the person has slept. A workout after midnight and before bed belongs to the day before.

## Rule

Day `D` begins when the night that ends on `D` begins. It ends when the next one begins. The app can only know a night once it is
over, so the change shows after waking up. The night belongs to `D`, so do its heart rate, HRV and other overnight values.

- **Which night.** Sessions resolved to one source, not a nap, at least 90 minutes asleep (time in bed if the source has no more),
  ending on the calendar day `D` and starting between noon on `D-1` and noon on `D`. Of these the one with the most sleep
  (`mainNight`). Nights that begin outside those hours count too if they begin between 19 hours before and 5 hours after the usual
  wake time. The night begins with the first stage asleep, rounded down to the minute. An earlier session of at least 90 minutes that ends at most two hours before it belongs to the same night.
- **No night recorded (yet).** `D` begins three hours before the usual wake time in the profile, never before 00:00 or after noon.
  04:00 with the default of 07:00. A night that arrives later moves the start.
- Calendar days stay the names of days. Travel and daylight saving keep working through the existing timeline.

## Design

1. `PulseCore.TimeZoneTimeline` gets an optional `dayStarts` (`nights: [LocalDay: Date]`, `usualWakeMinutes`). `start(of:)`, `interval`
   and `day(for:)` use it when present. `calendarStart(of:)` always means midnight. `mainNight` moves from PulseMetrics to PulseCore.
2. `PulseStore`: `timeZoneTimeline()` stays the calendar one (Apple Health hourly totals are aligned to it). New `dayTimeline()`.
   The nights are derived data, kept in one row of the existing `settings` table, so there is **no schema change** and old backups still
   restore. Every write that touches sleep, sources, source priority or the time zone recomputes the nights it can affect in the same
   transaction, compares them, and marks `D-1` and `D` dirty for each one that moved.
   `Transaction.mark` uses the day timeline.
3. If the row is missing (first launch after the update, restored old backup), `adoptDayStarts()` writes it and invalidates all summaries.
   `RollupCoordinator` calls it first.
4. `RollupCoordinator` reads the dirty days **before** the timeline, so a night that arrives in between makes the commit fail. The pass
   then stops and starts again.
5. Readings that cover a span and are not totals (Apple's resting heart rate covers a whole calendar day) belong to the day that
   contains their middle, not their start.
6. App: `HistoryStore.timeline` is the day timeline, and `today` follows from it. While the app is open it wakes up at the next
   possible start. Widgets carry the moment they become outdated instead of comparing calendar dates. The shortcut uses the same.
   Journal reminders set before the usual start of the day ask about the evening before.
7. Sleep editor defaults and the noon marks of the daily charts use the calendar start.

## Not part of this

Formulas stay the same. No new setting: the usual wake time already exists.
