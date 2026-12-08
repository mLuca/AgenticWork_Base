# ADR-0005: GitHub Token Tiers Without Server-Side Branch Protection, and Automated Pin Updates

* **Status:** Accepted (partially superseded by ADR-0010: Tier 0 "no write credentials" also requires host credential forwarding to be disabled; amended by ADR-0012: Tier 2 conditions, permissions and token delivery)
* **Date:** 2026-11-29
* **Supersedes (in part):** ADR-0002 (`GH_TOKEN` guidance) and the "hard remote boundary" wording in ADR-0003 and ADR-0004

---

## Context

1. ADR-0002, ADR-0003, and ADR-0004 name **GitHub branch rulesets on `main` plus a repo-scoped PAT** as the hard remote boundary behind the soft local guards (`AGENTS.md` rules, CLI deny lists, `.githooks/pre-push`). A live check (`gh api repos/mLuca/AgenticWork_Base/rulesets`) returned **HTTP 403: "Upgrade to GitHub Pro or make this repository public to enable this feature."** Private repositories on a GitHub Free personal account cannot use branch protection or rulesets, so for them that boundary does not exist.
2. The local guards are bypassable by design (`git push --no-verify`, `git -c core.hooksPath=/dev/null push`, unsetting `GIT_CONFIG_*`). Any credential that can write `main` is therefore a hole.
3. The pinned GitHub Actions and the Ubuntu base image drift without a mechanism to propose updates, and `ubuntu:24.04` was a floating tag. A bump of the base image must also bump `base-image/VERSION` (ADR-0004), which a bot PR will not do by itself.

## Decision

1. **Credentials are the hard boundary, in three tiers.** Every tier uses a fine-grained PAT scoped to the single repository and passed through a gitignored `.env` (`.env.example` documents them):
   * **Tier 0 (default): no `GH_TOKEN`.** Agents commit locally on task branches. The human pushes, opens PRs, and merges from the host. The container holds no write credentials.
   * **Tier 1: read-only inspection.** `Actions: Read`, `Pull requests: Read`, `Contents: Read`. Agents can inspect CI runs and PRs but cannot push or merge.
   * **Tier 2: draft PRs.** Adds `Contents: Read and write` and `Pull requests: Read and write`. Allowed **only** when `main` has server-side protection (public repo, or a plan that supports branch protection or rulesets). On GitHub Free private repos, Tier 2 is not recommended.
2. The local guards stay as defense in depth and are documented as soft: `AGENTS.md`, `.claude/settings.json`, the `agy` deny rules, and `.githooks/pre-push`.
3. **Automated pin updates.**
   * `.github/dependabot.yml` proposes weekly updates for `github-actions` (SHA pins with version comments) and for the `docker` ecosystem in `/base-image` only. `.devcontainer/Dockerfile` is excluded because it builds from a local image.
   * `base-image/Dockerfile` pins `FROM ubuntu:24.04@sha256:<OCI index digest>`, which covers `linux/amd64` and `linux/arm64`.
   * CI fails a PR that changes anything under `base-image/` without changing `base-image/VERSION` (`just check-image-version-bump`). `just check-template` already forces `.devcontainer/Dockerfile` to follow `VERSION`.
   * `base-image.yml` also runs on pushes to `main` that touch `base-image/**`.
   * The `ARG` pins for `just`, `taskmd`, `codex`, and `superpowers` remain manual.

## Alternatives Considered

1. **Make the repository public or upgrade the plan to enable rulesets:** Valid for projects that need Tier 2, but not something the template can assume.
2. **Rely on `.githooks/pre-push` as the boundary:** Rejected because it is trivially bypassable.
3. **Renovate instead of Dependabot:** Would also cover the `ARG` pins, but adds an external app. Revisit if the manual pins become a burden.

## Consequences

* **Positive:** The documented boundary matches what the platform can actually enforce. Bot PRs for Actions and the base image arrive weekly. A forgotten `VERSION` bump fails CI instead of silently mutating an image tag.
* **Negative / Tradeoffs:** On Free private repos the default workflow requires the human to push from the host. Dependabot `docker` PRs need a manual `VERSION` and `BASE_IMAGE_TAG` bump before CI passes. Digest pinning delays base-image security fixes until such a PR is merged (apt packages are still installed fresh at build time).
