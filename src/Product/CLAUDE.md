# Rules for shared PRODUCT code (src/Product)

This code ships to every customer. Changes here are only allowed on `product/<KEY>-...` branches.

- No customer names, customer IDs, site codes or "if customer == X" logic. Behaviour that differs per customer
  goes behind a configuration setting or an extension point (interface, strategy, event, plugin), with the
  current behaviour as the default.
- Keep public interfaces, message contracts, REST APIs and database schemas backward compatible. If a breaking
  change is unavoidable, it must be in the approved plan and marked as breaking in the PR and release notes.
- New extension points must be documented in `docs/` (what it is for, default behaviour, example).
- Consider every customer project that uses the code you change: search `src/Projects/` for usages and list
  any impact in the plan (but do not edit project code on a product branch).
