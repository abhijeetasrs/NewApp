---
description: Draft release notes and technical notes for a Jira fix version from approved, merged changes
argument-hint: <fix version> [previous-git-tag] [release-branch]
---
Draft release notes. Arguments from the developer: `$ARGUMENTS`
Read them in order as: **fix version** (required), **previous release tag** (optional), **release branch** (optional, default
`main`). If the fix version is missing, ask for it. Below, <version>, <tag> and <branch> mean these values.

1. With the Atlassian MCP tools, find tickets with `fixVersion = "<version>"` (all statuses). For each, note: change type,
   customer, summary, status and the **Release Note** field (or the "Release note" comment).
2. From git, collect the commits on `origin/<branch>` since <tag> (ask for it if missing).
   Group them by Jira key.
3. **Cross-check** and report problems first:
   - the fix version does not exist in Jira (then search the version name in ticket text and say so);
   - tickets in the fix version that are not Done, or have no merged commits;
   - merged commits with no ticket, or with a ticket from another fix version;
   - tickets without an approved plan in `docs/changes/<KEY>.md`, or without a release-note line.
4. Draft `docs/release-notes/<version>.md` only from the tickets' release-note lines and approved plans — do not invent features:
   - **Product changes** (all customers): new features, improvements, fixes — plain language for operations readers;
   - **Project changes**, one section per customer (so each customer's notes can be sent separately);
   - **Technical notes**: database migrations, configuration changes, breaking changes, equipment/safety-relevant
     behaviour, upgrade steps — taken from each plan's "Impact and risks";
   - the list of included Jira keys.
5. Show the draft and the problems list. Publish to Confluence only if the developer asks.
