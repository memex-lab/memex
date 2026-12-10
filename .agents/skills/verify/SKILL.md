---
name: verify
description: >-
  Self-verify Memex code changes like a QA engineer before committing or opening a PR.
  Use after implementing a feature or bugfix to state the user promise, run diff-selected
  regression scenarios via scripts/verify_pr.py, execute targeted reliability checks for the
  touched subsystem, and report exact commands, evidence, and uncovered device/platform gaps.
---

# Memex Self-Verification

Verify every change with concrete, user-observable evidence before committing or opening a PR. Do not rely on passing unit mocks as proof that a user journey works end to end.

## Workflow

1. **State the user promise in one sentence**:
   - Write what the user can now do (or what failure mode is prevented) from the user's entry point to the observable outcome.
   - Check `docs/user-feature-map.zh.md` to see which automated journey tests and invariants already cover this area, and where host tests stop vs. real-device acceptance (`docs/user-device-acceptance.zh.md`).

2. **Run diff-selected regression scenarios**:
   ```bash
   python3 scripts/verify_pr.py --base origin/main --list
   python3 scripts/verify_pr.py --base origin/main
   ```
   - If no scenario matches automatically, select the closest journey/widget tests from `docs/user-feature-map.zh.md` (or write a new regression test that fails before your fix and passes after) and state why you chose them.

3. **Run baseline static & contract checks matching the diff**:
   - Dart/Flutter changes:
     ```bash
     flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings
     ```
   - Localization (`l10n/` / `*.arb`) changes:
     ```bash
     python3 scripts/check_arb_key_parity.py
     ```
   - CI / tooling (`scripts/`, `.github/`) changes:
     ```bash
     python3 -m unittest discover -s tests/tools -v
     ```

4. **Apply ONLY the targeted reliability checklist for the area you touched** (pick the 3–6 items that apply; skip unrelated areas):
   - **Capture / Offline Queue / Tasks**:
     - Interleaving capture → delete pending item → reconnect does not resurrect deleted cards.
     - Duplicate retries or background isolate handoffs do not create duplicate cards or double side effects.
     - Rejected first saves preserve minted card IDs / drafts instead of silently dropping user text or attachments.
   - **Backup / Restore / SQLite / Storage / Account Switching**:
     - Recent writes still in SQLite WAL are included in backup and readable through business readback paths after restore.
     - Interrupted/halfway restore rolls back cleanly without corrupting the active workspace.
     - Account deletion or workspace switching drains in-flight work on the original folder and never leaks files, notifications, or search results across accounts.
     - Schema or backup-format migrations are checked against realistic old fixtures (differential comparison on identical inputs).
   - **Privacy / App Lock / Permissions**:
     - Unauthenticated foreground/background transitions never grant access; locked screens and task-switcher previews hide user content.
     - Refused or revoked permissions produce zero unintended system side effects and keep drafts intact.
   - **Timeline / Images / Comments / Search**:
     - List → detail → comment/reply → return preserves exact card ID, order, and visible pixels (stale failed image loads never overwrite the current item).
     - Pagination/filtering holds invariants under same-timestamp ties, edits, and deletions.
   - **Agent / Character / Settings**:
     - Tool permission boundaries and read-only constraints are enforced in code, not just prompts.
     - Changing one character/model role or failing a scheduling/provider call restores previous settings cleanly without breaking other roles.
   - **Native Startup / iOS / Android / UI**:
     - Cold start, warm start, deep links, and restart readback behave consistently; explicitly note what was only verified on Flutter host tests vs. simulator/real device.

5. **Keep evidence honest and clean**:
   - Never claim a simulator, real-device, or live-model flow passed unless you actually ran it; list uncovered conditions explicitly.
   - Never use real user diaries, personal credentials, or production tokens in tests, logs, or screenshots — use synthetic fixtures only.
   - Never hand-edit generated `*.g.dart` files or silence failing assertions to make tests green.

## Verification Report Format

Summarize before committing or handing off:

1. **User Promise** — one sentence.
2. **Commands Run & Results** — exact commands, matched scenarios, pass/fail counts, and target platform/commit.
3. **Key Invariants Checked** — the 3–6 targeted checks verified (including any bug caught and fixed during self-verification).
4. **Uncovered Scope** — what still requires device/simulator/real-model verification (reference `docs/user-device-acceptance.zh.md` where relevant).
