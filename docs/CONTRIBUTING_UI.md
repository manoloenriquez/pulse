# Building screens in Pulse

Read this before adding or changing a screen. It keeps the app reading as one product.

## Look

- Dark is the default; light is equally finished. Use only `Palette`, `Space`, `Radius`, `Font.metric` and the text styles. No literal colours, sizes in points or custom fonts in feature code.
- One idea per screen region. Prefer plain rows and whitespace over cards. A `.card()` groups things that belong together; cards never nest.
- Colour names a metric (recovery green, strain blue, sleep violet), it is not decoration. Never let colour alone carry meaning.
- Sentence case everywhere. No all-caps labels, no pills as decoration, no icon next to every line, no gradients for effect.
- Numbers use `MetricText` or `Font.metric`, so digits line up and units stay quieter than values.
- One primary action per screen, using `PrimaryActionButton`. Everything else is a plain or secondary button.
- Changes animate with `.settle` through `.motionAware(value:)`. Respect Reduce Motion.

## Words

- Short, calm and concrete. Say what happened and what to do next. No exclamation marks, no em dashes, no praise.
- Never present an estimate as a measurement. Never give a diagnosis or claim a cause.
- The product is called Pulse in text the user reads.

## States

Every screen has four states, and none of them is a dead end:

1. Loading: `LoadingState`, only when loading takes noticeable time.
2. Empty: `EmptyState` that says what will appear and offers the action that fills it.
3. Unavailable: a `Derived.unavailable` value shows `reason.explanation(for:)`. Missing data is never zero.
4. Error: `ErrorState` with a retry. Never swallow an error the user caused or needs to know about.

## Data

- Views read `HistoryStore`, `LiveMonitor`, `HealthController` and `WorkoutController` from the environment, and the database through `@Environment(\.services)`.
- Reload queries with `.task(id: history.revision)`. Do not poll.
- `history.today` is the current day; never compute it from `Date()`. Convert with `history.timeline`.
- Format through `@Environment(\.metricFormatter)`. Store canonical units, convert at the edge.

## Accessibility

- Dynamic Type up to accessibility sizes: no fixed heights around text; let rows wrap (`ViewThatFits`, `dynamicTypeSize.isAccessibilitySize`).
- Tap targets are at least 44 pt. Group a row into one element with a useful label. Charts have a spoken summary.
- Give controls stable `accessibilityIdentifier`s where a UI test needs them, in the form `screen.element`.
- Check at 375 pt width and at 440 pt width, in both appearances.
