# Spec 0003: Project Configuration (`.agenticwork.json`)

* **Status:** Draft
* **Date:** 2026-12-27
* **Related ADRs:** `docs/adr/0014-project-configuration.md` (Proposed; amends ADR-0005, ADR-0012 Decision 8 and ADR-0013 Decision 2), ADR-0006, ADR-0012, ADR-0013, spec 0002

---

## 1. Problem Statement

The template fixes one workflow for every derived project. Some of its choices are hardcoded in scripts, others are spread over several files, and the security profile is implicit:

| Setting | Where it lives today |
| :--- | :--- |
| Worker and Reviewer CLI | `claude` and `codex` in `scripts/herdr-start.sh`; per launch through `just herdr-start <worker> <reviewer>` |
| Limit of open agent PRs | `MAX_AGENT_PRS=2` in `scripts/agent-flow.sh` |
| Mark the PR ready on green CI | always, in `scripts/agent-pr.sh` (`pr-status`) |
| CI wait | 50 minutes, the default of `pr-status`; sized for the template's 45-minute image smoke build |
| `verify` timeout | 600 seconds, the default of `just verify` |
| Paths listed under **Gate changes** | `GATE_PATHS` in `scripts/agent-pr.sh`; no way to add `pyproject.toml`, `package.json` or a linter config |
| Token tier (ADR-0005) | implicit: whether `.env` holds a `GH_TOKEN`; Tier 1 (read-only) isn't implemented in the recipes |
| Who merges, and what enforces it | fixed: the human merges, enforced by `AGENTS.md` and deny lists only; spec 0002 Phase 2 would make GitHub's approval mandatory for every project |

**From the human (2026-12-27):** a user shouldn't be locked into one workflow. A serious public project wants spec 0002's required approval; a quick personal prototype wants a single account and no second GitHub user; a throwaway sandbox may even let agents merge.

## 2. Goals

* One tracked file, `.agenticwork.json`, holds a project's workflow defaults and its declared security profile, with built-in defaults for every key, so a project without the file behaves exactly as today.
* **Ergonomic keys** (CLIs, PR limit, ready on green, timeouts, extra gate paths) are plain defaults that arguments and environment variables still override.
* **Policy keys** (`github.tier`, `github.merge_gate`) can only make the recipes stricter than GitHub and the token allow. GitHub's rulesets and the token's scope stay the boundary.
* Spec 0002's Phase 2 becomes the `approval` merge gate, chosen per project.
* A sandbox project can opt into agents merging their own reviewed task PRs, through one recipe with fixed conditions, never through raw `gh`.

## 3. Non-Goals

* **Configuring the workflow's fixed points:** the `main` branch name, the 3-round circuit breaker, the `task/*`, `plan/*` and `fix/*` prefixes, exit codes and envelopes. Recipes, skills and CI depend on them, and changing them buys little.
* **Configuring the deny list** (spec 0002 Phase 1). Its source file is where a project adds rules; no config key removes one.
* **Per-agent model or effort settings.** They stay in each CLI's own config (`.codex/config.toml`, the CLIs' volumes).
* **The names of required CI checks.** `.github/rulesets/main.json` stays their single source; a test checks that each one exists as a job in the workflows (§4.6). A config key would be a third place to keep in sync.
* **A review mode without a Reviewer pane.** The handoff recipes assume one. A project that wants the human to review instead can use the Fast Lane today; anything more is a separate spec.

## 4. Proposed Design

### 4.1 The file

A plain JSON file at the repository root, read with `jq`, which the image already has. JSON with comments would need a second parser for the shell scripts.

```json
{
  "version": 1,
  "agents": { "worker": "claude", "reviewer": "codex" },
  "pr": {
    "max_open": 2,
    "ready_on_green": true,
    "ci_timeout_minutes": 50,
    "gate_paths": []
  },
  "verify": { "timeout_seconds": 600 },
  "github": { "tier": 2, "merge_gate": "human" }
}
```

| Key | Type and range | Default | Used by |
| :--- | :--- | :--- | :--- |
| `version` | `1` | `1` | the reader; a later format bump migrates explicitly |
| `agents.worker`, `agents.reviewer` | one of the CLIs `herdr-start` supports (`agy`, `claude`, `codex`, `shell`, and every CLI added through spec 0002 §4.6) | `claude`, `codex` | `herdr-start` |
| `pr.max_open` | integer 1–5 | `2` | `pick` |
| `pr.ready_on_green` | boolean | `true` | `pr-status`; with `false` it prints `[CI:GREEN]` and leaves the PR a draft |
| `pr.ci_timeout_minutes` | integer 1–9999 | `50` | `pr-status` |
| `pr.gate_paths` | array of repository paths | `[]` | `publish` (**Gate changes**), `merge` (§4.5); **added to** the built-in list, never replacing it |
| `verify.timeout_seconds` | integer 1–86400 | `600` | `just verify` |
| `github.tier` | `0`, `1` or `2` | `2` | every recipe that talks to GitHub (§4.3) |
| `github.merge_gate` | `"approval"`, `"human"` or `"agent"` | `"human"` | `setup-github`, `publish`, `merge`, the docs (§4.4) |

**Validation.** One reader, `scripts/agent-config.sh`, with `agc_get <key>`:
* An unknown key, a wrong type or a value out of range is an error (exit 1) that names the key, so a typo can't silently fall back to a default.
* A missing file or a missing key gives the built-in default.
* `merge_gate: "agent"` with a `tier` below 2 is an error: there would be no token to merge with.
* `agents.worker` equal to `agents.reviewer` is allowed, with a warning: `AGENTS.md` §3 recommends a different model or CLI for the fresh-context review.
* The gate validates the committed file (`just check` and `just check-template`).

**Precedence for ergonomic keys:** a recipe argument, then an environment variable (`WORKER_AGENT`, `REVIEWER_AGENT`, as today), then the config, then the built-in default.

### 4.2 Which copy counts

Agents edit tracked files on their branches, so a recipe never reads the policy from the working tree. **Every recipe reads the config from `main` as last synced:** `git show refs/remotes/origin/main:.agenticwork.json`, or local `main` where there's no remote-tracking ref (Tier 0 offline). The main checkout and every worktree therefore see the same values, and a change takes effect once its PR is merged.

This stops a branch from changing its own rules by accident. It doesn't stop a hostile agent: every local ref is writable by `dev`. That's why the policy keys can only add restrictions on top of GitHub's (§4.3, §4.4), and why the file is a built-in gate path: any change to it is listed under **Gate changes** in the PR body.

### 4.3 `github.tier`: a ceiling, never an override

The effective tier is the lower of the declared tier and what the token and GitHub allow:

| Declared | Behavior |
| :--- | :--- |
| `0` | No recipe loads the token, even if `.env` has one. Everything that needs GitHub exits 3 with the host commands, as Tier 0 does today. `pick` counts open PRs from local and remote-tracking branches only |
| `1` | The token is used for reads only: counting PRs in `pick`, watching CI in `pr-status`, the merged-PR checks of `cleanup-merged`. Pushes, remote branch deletions, creating or editing PRs, marking them ready and comments exit 3 with the host commands. `setup-github` prints the read-only token instructions of ADR-0005 |
| `2` | As today: the token publishes, and `publish` still verifies `main`'s protection first. If GitHub lacks it, `publish` exits 3 exactly as now |

A token that can do less than the declared tier still fails as it does today (401 or 403 → exit 3). `just setup-github` prints the token instructions for the declared tier and merge gate (§4.4).

### 4.4 `github.merge_gate`: who merges, and what enforces it

| Value | Who merges | What enforces it | Token in `.env` | Rulesets `setup-github` creates |
| :--- | :--- | :--- | :--- | :--- |
| `approval` | The human, after approving | **GitHub:** a required approval that agents can't give (spec 0002 Phase 2) | The machine user's classic token | Today's, plus `Human approval for main` |
| `human` (default) | The human | `AGENTS.md`, the deny list and the human's habit. The token, the human's own, could technically merge a green PR | A fine-grained single-repository token of the human's account (ADR-0012), as today | Today's |
| `agent` | Agents, through `just merge`, for reviewed task PRs without gate changes (§4.5); the human for everything else | The conditions in `just merge`, which agents could bypass with the token. **For sandboxes and throwaway projects only** | As for `human` | Today's |

**Rules that keep the file from weakening a boundary:**
* `publish` checks what the declared gate needs. With `approval` it also requires a qualifying approval rule on `main` (spec 0002 §4.4) and exits 3 without one. With `human` or `agent` it checks today's rules only. GitHub's own rules still apply either way, so declaring `human` on a repository that has the approval ruleset changes nothing on GitHub.
* Only `setup-github`, which the human runs with their own login, changes rulesets. Moving from `approval` to `human` deletes `Human approval for main` only after the script names it and the human confirms with `--yes`. A merged config change alone never removes a ruleset.
* `agent` doesn't lift any rule in the deny list: agents still never run `gh` themselves, and `just merge` calls it as a child process like every recipe.

**Defaults:**
* A missing key means `human`, today's behavior, so existing clones and derived projects don't change.
* `README.md` recommends `approval` for public or shared projects.
* `AgenticWork_Base` itself declares `human` until the machine user exists, and switches to `approval` in the live-run task of spec 0002 Phase 2.

### 4.5 `just merge <id>` (only with `merge_gate: "agent"`)

A new recipe, run from the task's worktree after `[CI:GREEN]`. It merges only when every condition holds, and otherwise exits 2 with the reason, which leaves the PR to the human:

1. The declared merge gate on `main` is `agent`. Otherwise it exits 1.
2. The branch is `task/<id>-*`. `plan/*` PRs stay the human's gate on the task list, and `fix/*` PRs have no task file to carry an approval.
3. The task on the branch's head is `completed` with the `approved` tag, as `check-task-approvals` requires anyway.
4. The PR is open, not a draft, its head is the pushed `HEAD`, and every required check is green on it.
5. **No gate changes:** the PR's diff against its merge base touches none of the built-in gate paths, `.agenticwork.json` or `pr.gate_paths`. CI runs the PR branch's own `justfile`, scripts and tests (spec 0001 §4.7), so a PR that changes them always needs the human.
6. The merge method is one the ruleset allows (`allowed_merge_methods`), first in the order merge, squash, rebase.

It then merges through the library (`agh_gh pr merge` with `--match-head-commit`, so a push in between makes it fail), prints `[PR:MERGED] <url>`, and the Worker runs `just cleanup-merged` from the main checkout as after any merge.

**What `agent` gives up.** The Reviewer's approval becomes the last review before `main`. The human's remaining gates are the spec, the plan PR, any PR with gate changes, and blocked tasks. A project with an incomplete `pr.gate_paths` (for example a linter config that isn't listed) lets agents merge a weakened check. `setup-github` and `README.md` say so when the gate is `agent`.

**`AGENTS.md` §6** keeps "never merge" as the rule and adds the one exception: in a project whose `main` declares `merge_gate: "agent"`, agents merge `task/*` PRs only through `just merge`. A host assistant never merges in any mode.

### 4.6 Changes per file

| File | Change |
| :--- | :--- |
| `.agenticwork.json` (new) | The template's own values: tier 2, `human`, a 50-minute CI wait for its image smoke build |
| `scripts/agent-config.sh` (new) | Reader and validator, `agc_get`, reading from `main` (§4.2) |
| `scripts/herdr-start.sh` | Worker and Reviewer default from the config |
| `scripts/agent-flow.sh` | `pick`'s limit from `pr.max_open`; tier 0 skips the token |
| `scripts/agent-pr.sh` | `pr-status`'s default wait and ready step; `publish`'s gate paths (built-ins plus `.agenticwork.json` plus `pr.gate_paths`) and its per-gate protection check; `merge` (§4.5) |
| `scripts/agent-github.sh` | Tier ceiling in `agh_load_token` (0: no token) and a read-only guard for writes (1) |
| `scripts/setup-github.sh` | Token instructions and rulesets per tier and gate; confirmed removal of the approval ruleset |
| `justfile` | `verify`'s default from the config; new `merge` recipe |
| `template.just` (`init-project`) | Keeps `.agenticwork.json`; deletes this spec like specs 0001 and 0002 |
| `tasks/001-configure-project-toolchain.md` | A step to review `.agenticwork.json`: CI wait, gate paths for the project's manifests and linter configs, merge gate |
| Tests | bats for the reader (defaults, unknown keys, ranges, the `agent`-needs-tier-2 rule, reading from `main`), each recipe's use of its keys, `merge`'s six conditions, and a check that each required check in `.github/rulesets/main.json` is a job name in `.github/workflows/` |
| Docs | `AGENTS.md` §1, §3 and §6, `README.md`, `explainer/index.html`, `.env.example`, the `work-task` skill (`just merge` in `agent` mode) |

### 4.7 Rollout

1. **Config file and ergonomic keys** (§4.1, §4.2, the ergonomic rows of §4.6). Independent of spec 0002; can run alongside its Phase 1.
2. **Policy keys:** `github.tier` (§4.3) and the `human` gate's checks, then the `approval` gate as spec 0002 Phase 2.
3. **`agent` gate:** `just merge` and its docs (§4.5), after step 2.

### 4.8 Decisions for the Human Gate

| Id | Decision | Recommendation | Alternative |
| :--- | :--- | :--- | :--- |
| C1 | Format and place | `.agenticwork.json` at the root, plain JSON | JSONC or YAML (a second parser); a file under `.agents/` (less visible) |
| C2 | Which copy recipes read | `main` as last synced, for every key | The working tree for ergonomic keys (two sources to explain) |
| C3 | Tier and merge gate as one model | Tier as a ceiling; one `merge_gate` enum, not separate "four eyes" and "agent may merge" switches that could contradict each other | Two booleans |
| C4 | Default merge gate | `human` (today's behavior); `approval` recommended in the docs for public or shared projects | `approval` by default, which needs a second GitHub account before the first publish |
| C5 | `agent` gate | Build it last (§4.7 step 3), `task/*` only, refused for gate changes | Design only, build when a project asks for it |
| C6 | Gate paths | Additive only; `.agenticwork.json` always included | Fully configurable (a project could drop `scripts/`) |

## 5. Edge Cases & Failure Modes

| Scenario | Expected Behavior |
| :--- | :--- |
| No `.agenticwork.json` (an existing clone, an older derived project) | Built-in defaults everywhere: today's behavior |
| Unknown key, wrong type or out-of-range value | Exit 1 naming the key; the gate fails on the committed file |
| `merge_gate: "agent"` with `tier` 0 or 1 | Validation error |
| A branch changes `.agenticwork.json` | No effect until merged; listed under **Gate changes**; `just merge` refuses the PR |
| An agent edits local `main` or `refs/remotes/origin/main` to change the policy | Possible (local refs are agent-writable). The declared gate is then wrong locally, but GitHub's rules don't change: with `approval` on GitHub, a merge still needs the human's approval |
| Declared `approval`, but the approval ruleset is missing | `publish` exits 3 and names `setup-github` |
| Declared `human`, but the approval ruleset exists | Allowed: GitHub stays stricter than declared |
| Declared tier 0 with a token in `.env` | The token is never loaded; recipes exit 3 with host commands |
| Declared tier 2, but `main` isn't protected | `publish` exits 3, as today |
| `just merge` on a PR with a change under `scripts/` or in a path from `pr.gate_paths` | Exit 2: "gate changes, the human merges" |
| `just merge` while the head moved after CI went green | `--match-head-commit` makes the merge fail; exit 2, run `pr-status` again |
| `just merge` with `merge_gate` other than `agent` | Exit 1: merging is the human's |
| `pr.ready_on_green: false` | `[CI:GREEN]` is printed, the PR stays a draft, and the Worker reports that the human marks it ready |
| `agents.worker` names a CLI the image doesn't have | `herdr-start` fails with the supported list, as for an unknown argument today |
| `max_open: 1` | `pick` returns exit 2 while one agent PR is open: strictly serial |
| `init-project` in a new project | The file is kept with the template's values; task 001 reviews them |

## 6. Architecture & ADR Impact

* **New ADR-0014 (Proposed):** the project configuration file, its two kinds of keys, the ceiling rule and the three merge gates. It:
  * amends ADR-0005: the tier is declared and capped, and Tier 1 becomes a supported read-only mode;
  * amends ADR-0012 Decision 8: agents still never merge, except through `just merge` in projects whose `main` declares `agent`;
  * amends ADR-0013 Decision 2: Phase 2 is the `approval` gate, chosen per project, not a change for every project.
* **Spec 0002** is amended accordingly (§2, §4.4, §4.7, §4.8 D13, §6, §7).
* **Docs:** `AGENTS.md` §1 (where to find the project's settings), §3 (the merge step per gate) and §6; `README.md` ("Architecture at a Glance", choosing a profile); `explainer/index.html`; `.env.example` (token per tier and gate).
* **Derived projects:** keep `.agenticwork.json`, the reader and ADR-0014; `init-project` deletes this spec.

## 7. Acceptance Criteria

Step 1, config file and ergonomic keys:
* [ ] `.agenticwork.json` exists with the template's values, and the gate validates it.
* [ ] The reader returns built-in defaults for a missing file or key, rejects unknown keys, wrong types and out-of-range values with a message naming the key, and reads from `main` as last synced.
* [ ] `herdr-start`, `pick`, `pr-status`, `verify` and `publish` take their defaults from the config; arguments and the existing environment variables still override them.
* [ ] `pr.gate_paths` adds to the built-in gate paths, which include `.agenticwork.json`.
* [ ] A test fails when a required check in `.github/rulesets/main.json` isn't a job name in `.github/workflows/`.

Step 2, policy keys:
* [ ] Declared tier 0 never loads a token; tier 1 makes every write exit 3 with host commands and keeps reads working.
* [ ] `publish` requires the approval rule only when the declared gate is `approval`.
* [ ] `setup-github` prints token instructions for the declared tier and gate, creates the approval ruleset only for `approval`, and removes it only after naming it and getting `--yes`.

Step 3, `agent` gate:
* [ ] `just merge` refuses (exit 2) for each failed condition of §4.5 and merges only when all hold, with `--match-head-commit`.
* [ ] It exits 1 unless `main` declares `agent`.
* [ ] `AGENTS.md` §6 and the `work-task` skill describe the exception and its limits.
* [ ] `just check-template` passes after each step.

## 8. Verification Plan

* **bats** for the reader, the tier ceiling, `pick`'s limit, `pr-status` with `ready_on_green: false`, `publish`'s gate paths and per-gate check, `setup-github`'s payloads per gate, and each `merge` condition, with `gh` stubbed as in the existing tests.
* **Live,** in the template with tier 2 and `human`: one `pick` → `publish` → `pr-status` run with a changed `ci_timeout_minutes` and `max_open: 1`.
* **Live `agent` gate,** in a throwaway repository: a reviewed task PR merges through `just merge`; one with a change under `scripts/` is refused; a push after green makes the merge fail.
