# Contributing

Thank you for helping. A few rules keep Pulse trustworthy.

1. **Do not copy code from OpenStrap Edge, NOOP or other apps** with licences that MIT cannot include, and do
   not add decompiled or leaked material. Describe where knowledge about a device comes from.
2. **No circumvention.** Changes that forge credentials, modify firmware, get around membership checks or
   attack a device's protection are not accepted.
3. **Never invent data.** Missing input means an unavailable value with a reason. No zero, no guess.
4. **No network requests, analytics or accounts.**
5. **Claims need evidence.** Mark a device as verified only after testing it on hardware, with versions and date.

## Workflow

- Read [AGENTS.md](AGENTS.md) for the layout, and [docs/CONTRIBUTING_UI.md](docs/CONTRIBUTING_UI.md) before
  changing a screen.
- Changing a formula: update `docs/ALGORITHMS.md` and the tests in the same commit, and raise the algorithm
  version so stored days are recalculated.
- Changing the database: add a new migration. Never edit a released one. See `docs/DATA_MODEL.md`.
- Before a pull request, run the checks in [docs/TESTING.md](docs/TESTING.md). For screens, attach dark and
  light screenshots at a small and a large size.

Report security or privacy problems privately to the maintainers rather than in a public issue. Never attach a
database, backup or export to an issue: they contain health data.
