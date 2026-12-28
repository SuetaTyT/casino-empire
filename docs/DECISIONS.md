# Technical Decision Register

This file is the decision log for CASINO EMPIRE. Update it when a decision changes; do not create competing architecture documents for each agent review.

## Accepted working decisions

| ID | Decision | Status |
|---|---|---|
| D-001 | Roblox Studio and Luau are the implementation platform. | Accepted |
| D-002 | Server is authoritative; clients send intentions and never decide economic outcomes. | Accepted |
| D-003 | One persistent profile key per player. | Accepted |
| D-004 | Profile writes are centralized in one ProfileWriter per active profile. | Accepted |
| D-005 | Use UpdateAsync for profile commits; do not use SetAsync for profiles. | Accepted |
| D-006 | Session ownership uses a lock and monotonically increasing epoch. | Accepted |
| D-007 | Match Record is the durable source of truth for match result and rewards. | Accepted |
| D-008 | Match states are REGISTERING, RUNNING, FINAL, ABORTED; FINAL and ABORTED are terminal. | Accepted |
| D-009 | Reward claim and ticket removal occur in the same profile commit. | Accepted |
| D-010 | No entry fee, wager, or Cash stake for PvP participation. | Accepted |
| D-011 | TournamentTokens are cosmetic-only. | Accepted |
| D-012 | Unreadable or missing Match Record must not cause a ticket to be deleted. | Accepted |

## Provisional choices requiring prototype validation

| ID | Choice | What must be tested |
|---|---|---|
| P-001 | Lease, heartbeat, and expiry timing. | Delayed requests, clock skew, lock takeover, host outage. |
| P-002 | Exact ACQUIRE / COMMIT / RELEASE idempotency protocol. | Lost response after each operation, including RELEASE. |
| P-003 | Revision and writeId rules. | Repeated UpdateAsync callbacks, concurrent mutation, ambiguous outcome. |
| P-004 | Ordinary build changes may be batched while critical operations commit before acknowledgement. | Crash-loss window, build rate, queue behavior, profile size. |
| P-005 | Match host lease and hard deadline recover abandoned matches. | Live host during DataStore outage, FINAL vs ABORTED race. |
| P-006 | Periodic TicketReconciler checks open tickets. | Late ticket creation, roster exclusion, offline participant, duplicate signals. |
| P-007 | Five open match tickets per profile as a provisional cap. | Recovery backlog and player experience. |
| P-008 | 500 furniture items per wing. | Full 16-player server performance and mobile profiling. |

## Open questions

1. What exact policy ends an abandoned REGISTERING or RUNNING match?
2. Does a player who disconnects after RUNNING retain eligibility for the final reward?
3. Can match participants be on different servers in the MVP, or must they be co-located with the host?
4. What exact approved rewards may Business Wars grant? Cash is not approved by default.
5. What is the safe retention policy for terminal Match Records?
6. What is the acceptable loss window for unsaved ordinary construction changes?
7. What profile size warning and hard-stop thresholds should be used after measurement?

## Change control

- An accepted decision changes only when a concrete contradiction, implementation failure, Roblox platform constraint, or approved GDD change is documented.
- Record the reason, affected modules, migration implications, and tests required.
- Agent suggestions are not accepted automatically.
