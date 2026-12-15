# Rules for customer PROJECT code (src/Projects/<Customer>)

Changes here are only allowed on `project/<customer>/<KEY>-...` branches, and only inside that customer's folder.

- Customise through the product's extension points, configuration and events. Never copy product code into a
  project to modify it ("fork by copy-paste").
- If the requirement cannot be met without changing product code, STOP. Explain what product change is needed
  and propose a separate PRODUCT ticket; do not work around it with reflection, inheritance hacks or duplicated logic.
- Keep customer-specific configuration in the project's own config files, not in product defaults.
- Never reference another customer's project.
