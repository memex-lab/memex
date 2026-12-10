---
name: verify
description: >-
  Self-verify Memex code changes like a QA engineer before committing or opening a PR.
  Use after implementing a feature or bugfix to state the user promise, run diff-selected
  regression scenarios via scripts/verify_pr.py, check touched invariants against
  docs/user-feature-map.zh.md and AGENTS.md, and report exact evidence and uncovered gaps.
---

# Memex Self-Verification

Verify every change with concrete, user-observable evidence before committing or opening a PR. Do not rely on passing unit mocks as proof that a user journey works end to end.

## Workflow

1. **State the user promise & locate authoritative invariants**:
   - Write one sentence describing what the user can now do (or what failure mode is prevented) from the user's entry point to the observable outcome.
   - Look up the touched user journey and invariants in `docs/user-feature-map.zh.md` (`全部功能和验收边界` and `应长期保持的属性`) and check which real-device checks remain outside host tests in `docs/user-device-acceptance.zh.md`.

2. **Run diff-selected regression scenarios**:
   ```bash
   python3 scripts/verify_pr.py --base origin/main --list
   python3 scripts/verify_pr.py --base origin/main
   ```
   - If no scenario matches automatically, run the closest journey/widget tests linked in `docs/user-feature-map.zh.md` (or add a focused regression test that fails before your fix and passes after) and state why you chose them.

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

4. **Check touched invariants & Memex architecture guardrails**:
   - Verify the relevant rows in `docs/user-feature-map.zh.md` (`应长期保持的属性`) for the subsystem you touched (skip unrelated rows).
   - Check Memex cross-cutting guardrails in `AGENTS.md`:
     - **Layer & managed-storage boundaries**: views hold no business logic; ViewModels do not depend on `BuildContext`; workspace files go through owning services (`FileSystemService`, `CharacterService`, `ChatService`, `BackupService`, etc.) rather than raw `dart:io`.
     - **Permissions & Quick Query**: tool permissions and Quick Query read-only restrictions are enforced in code, not just prompts.
     - **Migrations & generated code**: schema or backup-format changes are verified against realistic old fixtures; generated `*.g.dart` files are regenerated via `build_runner`, never hand-edited.

5. **Keep evidence honest and clean**:
   - Never claim a simulator, real-device, or live-model flow passed unless you actually ran it; list uncovered conditions explicitly.
   - Never use real user diaries, personal credentials, or production tokens in tests, logs, or screenshots — use synthetic fixtures only.
   - Never weaken or silence failing assertions just to make tests green.

## Verification Report Format

Summarize before committing or handing off:

1. **User Promise** — one sentence.
2. **Commands Run & Results** — exact commands, matched scenarios, pass/fail counts, and target platform/commit.
3. **Key Invariants Checked** — the touched invariants from `docs/user-feature-map.zh.md` / `AGENTS.md` that were verified (including any bug caught and fixed during self-verification).
4. **Uncovered Scope** — what still requires device/simulator/real-model verification (reference `docs/user-device-acceptance.zh.md` where relevant).
