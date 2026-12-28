# CASINO EMPIRE — Architecture Baseline

**Status:** working baseline for the first prototype  
**Revision label:** v2.2 consolidation (not production-approved)  
**Last consolidated:** 2026-12-28

> This document is the single working architecture reference. It consolidates the project's current decisions; it does not claim that code has been implemented or tested. Items marked provisional must be validated in a Roblox test experience.

## 1. Product and platform

CASINO EMPIRE is a Roblox hotel tycoon / management / social / PvP simulation.

- Platform: Roblox Studio, Luau.
- Target devices: PC and mobile.
- Server-authoritative gameplay. The client sends requests; the server validates ownership, permissions, prices, distances, limits, and outcomes.
- The city supports up to 16 players per server.
- 8 physical plots, each divided into 2 independent hotel wings: 16 independently owned hotels.
- Hybrid camera and hybrid construction: prepared room modules plus free furniture placement.
- Casino theme is decorative only. No bets, wagers, roulette/card betting, random cash prizes, or paid random rewards.

## 2. Main gameplay systems

1. Hotel ownership, loading, saving, and release of a temporary server wing.
2. Construction: rooms and furniture, placement validation, storage, undo/cancel, and mobile-friendly snapping.
3. Guests: server-controlled guest state and service outcomes; clients render nearby visual representations.
4. Staff: hiring and task assignment; no recurring salary deductions in the current design.
5. Economy and progression.
6. Hotel visits, access settings, and helper permissions.
7. Business Wars as the first competitive mode. Arena and Security Raid are later phases.

## 3. Profile and persistence principles

- One persistent DataStore key per player profile.
- Profile data is stored as serializable tables, not Roblox Instances or CFrames.
- A session lock prevents two servers from intentionally owning the same profile at once.
- A monotonically increasing `epoch` fences off old sessions.
- All profile mutations are routed through one server-side `ProfileWriter` queue. Other systems request mutations; they do not write profile keys themselves.
- Profile writes use `UpdateAsync`; `SetAsync` is not allowed for profile persistence.
- Only the current session owner may commit profile changes. Writes must validate owner, epoch, lease validity, and the expected profile revision.
- There is at most one in-flight write per profile.
- An ambiguous write result is **UNKNOWN**, not a confirmed failure. The writer must resolve it using the same operation identity before allowing a later write.
- Critical operations (purchases, hiring, reward claims) must be durably committed before success is shown to the player.
- Ordinary high-frequency construction changes may be batched. They still pass through the same writer. The exact batching and acceptable crash-loss window must be validated before production.
- Profile schema includes the complete game profile: Cash, XP, Reputation, TournamentTokens, hotel, rooms, furniture, storage, staff, progress, and future approved fields.
- First-time profile defaults must follow the GDD: $500 and one standard room.
- Current persistence prototype representation for the starter room: `data.building.starter_room_1 = { kind = "room", defId = "room_standard" }`. This is a data-only definition reference; the room template, dimensions, placement, and rendering are owned by the later hotel/build catalog implementation. Do not treat this minimal persistence record as a completed room-placement system.
- Starter values are created only when the profile key is absent. Existing profiles are never topped up or re-seeded on load, even if their Cash is zero or their building table is empty.

### Important implementation caveat

The detailed ACQUIRE / COMMIT / RELEASE retry algorithms, lease timing, metadata preservation, revision handling, and batch-flush policy remain implementation-critical. They must be tested with a fault-injecting fake adapter and a published Roblox test experience before production approval.

## 4. Match records and reward tickets

The first target is Business Wars.

- Each match has a unique `matchId` and one durable Match Record.
- Match state machine: `REGISTERING → RUNNING → FINAL | ABORTED`.
- `FINAL` and `ABORTED` are terminal and cannot be overwritten.
- The Match Record is the source of truth for the result and approved rewards.
- Each participant receives a ticket `pending[matchId]` in their own profile before the match starts.
- A match can enter `RUNNING` only after the final participant roster is fixed and all included tickets are confirmed.
- Only the current owner of a participant's profile may claim a reward.
- Claiming a reward and removing its ticket happen in one profile commit.
- If the Match Record is missing, unreadable, or has an unknown schema, the ticket is retained and checked later.
- Match registration, cancellation, delayed ticket writes, host failure, and abandoned matches need explicit recovery tests.

### Match rewards and currencies

- No entry fee, stake, wager, or Cash deduction for joining a match.
- TournamentTokens are reserved for PvP cosmetics.
- Cash must not be added as a Business Wars reward unless the GDD explicitly approves it.
- Reward currency and amount must be server-validated against an allowlist and configured limits.

### Provisional recovery design

A host lease / deadline and a recovery path for abandoned `REGISTERING` or `RUNNING` records are required. Exact timings and who may finalize an abandoned record remain provisional until implemented and tested. A recovery process must never overwrite a terminal record.

## 5. Economy and progression boundaries

- Separate resources: Cash, XP, Reputation, TournamentTokens.
- TournamentTokens are cosmetic-only; they are not purchased with Robux and are not converted into Cash, XP, or Reputation.
- Hotel stars (1–5) are separate from player level.
- Current progression target: levels 1–50.
- No Cash transfers between players.
- Offline income is a separate, bounded hotel-income calculation; it does not grant XP, Reputation, or TournamentTokens.

## 6. Initial scale targets

- Up to 16 players per server.
- Up to 12 guest NPCs per hotel wing.
- Up to 500 furniture items per wing as the current design target; performance must be measured.
- Furniture grid: 0.5 stud; furniture rotation: 15 degrees.
- Room grid: 4 studs; room rotation: 90 degrees.
- Target: acceptable performance on weaker mobile devices; the 30 FPS target requires profiling and is not yet demonstrated.

## 7. Roblox service layout (intended)

- `ServerScriptService`: authoritative services and persistence modules.
- `ReplicatedStorage`: shared definitions, remotes, and client/server contracts.
- `ServerStorage`: server-only templates and assets.
- `StarterPlayer` / `StarterGui`: client controls and presentation.
- `tests/`: test plans and test harnesses.

Exact module boundaries may be refined during implementation, but profile writes must remain centralized.

## 8. Release gates

Do not mark persistence or reward delivery as production-ready until:

1. Fake DataStore tests cover ambiguous writes, concurrent callbacks, stale revisions, lock takeover, and shutdown.
2. Match tests cover every crash point in registration, start, finalization, and claim.
3. Real DataStore tests run in a separate published test experience.
4. Profile size, request budgets, server load, and mobile performance are measured.
5. All unresolved decisions in `DECISIONS.md` that affect correctness are closed.
