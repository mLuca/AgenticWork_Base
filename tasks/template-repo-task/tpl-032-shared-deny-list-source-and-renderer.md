---
id: "tpl-032"
title: "One deny list in .agents/guards.json, rendered per CLI, with a drift test"
status: completed
priority: high
dependencies: []
touches:
  - ".agents/guards.json"
  - ".claude/settings.json"
  - "scripts/render-guards.sh"
  - "tests/render-guards.bats"
tags: ["template-maintenance", "guards", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/render-guards.bats"
completed_at: 2026-12-28
---

# Shared Deny List: Source, Renderers, Drift Test

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.3, §7 (Phase 1), §8
* `docs/adr/0013-agent-agnostic-guards.md` Decision 1

## Context & Scope

Each CLI has its own hand-written deny rules, and Codex has none. This task creates the single source and the renderers. It doesn't touch `base-image/`, so it needs no image bump; `tpl-033` puts the rendered files into the image.

In scope:
* **`.agents/guards.json`:** every denied action once, with its scope (`container`, or `container` and `host`) and, per CLI, a reason where its format can't express the rule. Actions as in spec §4.3: the `gh` family, the `git push` family, `curl`/`wget` to `api.github.com` (a known gap), reading `.env` files, `rm -rf /`. Add the four spellings the repo's `.claude/settings.json` denies today (force push, push to `main` or `master`, `gh pr merge`, `gh repo delete`) with scope `host`, because a host session may use other `git push` and `gh` commands when the human asks.
* **`scripts/render-guards.sh <target>`:** prints one rendered file to stdout, with `jq`. Targets: `claude-managed`, `claude-repo`, `codex-requirements` (TOML), `codex-rules` (the same rules as a `.rules` file, for `codex execpolicy check`) and `agy`. The `agy` output carries a placeholder for the workspace path.
* **`.claude/settings.json`:** its `permissions.deny` becomes the `claude-repo` output. Other keys in the file would be kept.
* **`tests/render-guards.bats`:** the drift test.

Rule formats, checked while planning against the documentation, Claude Code `2.1.358` and Codex `0.172.0` in the devcontainer:
* **Claude Code, `.env`:** use absolute patterns, `Read(//**/.env)`. A pattern without `//` is anchored at the current directory, so from `.worktrees/task-<id>` it doesn't cover the main checkout's `.env`, which holds the token. Tested with `--dangerously-skip-permissions`: today's rules let a worktree session read that file, and `Read(//**/.env)` stops both the `Read` tool and `cat`, `sed` and `grep` on it. No `Bash(cat …)` rule is needed; today's `Bash(cat .env*)` also blocks `.env.example`.
* **Claude Code on a Windows host:** the documentation says paths are normalized to POSIX form and `//**/.env` matches across all drives, so `claude-repo` needs no extra rule. `Read(/.env)` wouldn't help: from a worktree it doesn't cover the main checkout either.
* **Claude Code, known gap:** `grep -r <text> <directory>` still prints a denied file's lines. List it in the source.
* **Claude Code, `.env.*`:** a `!` exception doesn't reach `//` patterns, and an allow rule can't override a deny. So list the usual names (`.env.local`, `.env.*.local`, `.env.development`, `.env.production`, `.env.staging`, `.env.test`) instead of `.env.*`, and leave `.env.example` out.
* **`agy`:** `read_file(…)` takes literal absolute paths. Mark `.env.*.local` as not expressible for `agy`; never render a `*` into its settings.
* **Codex:** `requirements.toml` takes `pattern = [{ token = "git" }, { token = "push" }]` with `any_of` for alternatives; a `.rules` file takes plain strings and lists. `codex execpolicy check` reads only `.rules` files. The TOML form was confirmed while planning: Codex loads it, and rejects a bad file at start. `tpl-033` checks the rendered file that way.

Out of scope:
* Installing anything into the image, `agent-container-init.sh`, and the version bump: `tpl-033`.
* A Copilot renderer (spec Decision D3). The source names Copilot only in its notes.

## Acceptance Criteria

* [ ] `.agents/guards.json` lists every action of spec §4.3 once, and names a reason for each rule a CLI can't express (at least: Codex can't deny file reads under `danger-full-access`).
* [ ] The Claude output denies both `Bash(gh)` and `Bash(gh *)`, and both forms of `git push`.
* [ ] No rule rendered for `agy` contains a `*`.
* [ ] No rendered rule matches `.env.example`, and the Claude rules cover a `.env` above the current directory.
* [ ] `.claude/settings.json` holds only host-suitable rules. It doesn't deny `git push` or `gh` as whole families.
* [ ] `codex execpolicy check` reports `forbidden` for `gh`, `gh pr view 1`, `git push`, `git push origin x` and `rm -rf /`, and no match for `git status` and `cat .env.example`. The test is skipped only where `codex` isn't installed (the CI runner; the gate in the container runs it).
* [ ] The drift test fails when `.claude/settings.json` differs from its rendering, and when a CLI misses a rule that isn't listed as not expressible.
* [ ] `just check-template` passes.

## Verification

* `bats tests/render-guards.bats`
* `just check-template`
