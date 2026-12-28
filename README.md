# CASINO EMPIRE

Roblox hotel / casino-themed tycoon and management game. Casino elements are decorative only; the game does not use betting, wagers, or gambling mechanics.

## Project status

**Pre-production / prototype phase.** Architecture notes are being consolidated. Code is not considered accepted until it has been reviewed and tested in a Roblox test experience.

## Repository map

- [Documentation](docs/README.md)
- [Architecture baseline](docs/ARCHITECTURE.md)
- [Technical decisions and open questions](docs/DECISIONS.md)
- [Change history](docs/CHANGELOG.md)
- `src/` — Roblox Luau source, organized by Roblox service.
- `tests/` — test plans and test harnesses.

## Working rules

1. This repository is the central source of truth for accepted project files.
2. Agent-generated code starts as **DRAFT** until reviewed.
3. **REVIEWED** means code review is complete; **TESTED** means the stated tests were actually run.
4. Never store passwords, API keys, cookies, private tokens, or other credentials here.
5. Do not silently replace an accepted module. Record the reason and preserve the change history.
