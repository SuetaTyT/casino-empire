# ServerScriptService source

Place server-authoritative Luau modules here, organized by system.

Planned initial modules:
- `ProfileWriter.lua` — only module allowed to commit player profile changes.
- `DataStoreAdapter.lua` — isolated DataStoreService wrapper / test seam.
- `MatchService.lua` — durable match lifecycle and Match Record transitions.
- `TicketReconciler.lua` — reconcile tickets against Match Records through ProfileWriter.

**No implementation is accepted yet.** Add a module only after its full code has been reviewed. Record its status and test evidence in the module header or a nearby README.
