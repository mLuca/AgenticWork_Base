# ==============================================================================
# Template-only recipes (AgenticWork_Base itself; see ADR-0007)
# ==============================================================================
# Loaded from `justfile` via `import? 'template.just'`. `just init-project` deletes this file in a
# derived project, which turns the import into a silent no-op.

# Run checks on the template infrastructure itself (the verification gate of AgenticWork_Base)
check-template: refuse-test-shard validate-tasks lint-shell validate-json hadolint check-image-pin check-ci-pins check-explainer-drift check-docs-drift test-template
    @echo "==> [just check-template] All template checks passed."

# The gate's pass stands for every test, and `just handoff` records it. `just test-template` may run a part.
[private]
refuse-test-shard:
    @[ -z "${TEST_SHARD+set}" ] || { echo "ERROR: TEST_SHARD is set, so the gate would run only a part of the tests. Run: unset TEST_SHARD" >&2; exit 1; }

# The explainer must name the Ubuntu release of base-image/Dockerfile and the image version of
# base-image/VERSION (its next patch is allowed in upgrade examples), and no stale ones (tpl-006).
check-explainer-drift:
    #!/usr/bin/env bash
    set -euo pipefail
    page=explainer/index.html
    for f in base-image/Dockerfile base-image/VERSION "${page}"; do
        [ -f "${f}" ] || { echo "ERROR: ${f} not found." >&2; exit 1; }
    done
    release="$(sed -n 's/^FROM[[:space:]].*ubuntu:\([0-9][0-9]\.[0-9][0-9]\).*/\1/p' base-image/Dockerfile | head -n 1)"
    [ -n "${release}" ] || { echo "ERROR: could not read the Ubuntu release from the FROM line of base-image/Dockerfile." >&2; exit 1; }
    version="$(tr -d '[:space:]' < base-image/VERSION)"
    [[ "${version}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || { echo "ERROR: base-image/VERSION is not X.Y.Z: '${version}'." >&2; exit 1; }
    next="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$((BASH_REMATCH[3] + 1))"
    status=0
    # Every Ubuntu release mentioned (Ubuntu 26.04, ubuntu:26.04, Ubuntu&nbsp;26.04) must be the current one.
    ubuntu="$(grep -noiE 'ubuntu([[:space:]:]|&nbsp;)*[0-9]{2}\.[0-9]{2}' "${page}" || true)"
    stale="$(grep -vE "[^0-9.]${release//./\\.}\$" <<< "${ubuntu}" | grep . || true)"
    if [ -n "${stale}" ]; then
        echo "ERROR: ${page} names an Ubuntu release other than ${release} (base-image/Dockerfile):" >&2
        echo "${stale}" >&2
        status=1
    elif [ -z "${ubuntu}" ]; then
        echo "ERROR: ${page} does not mention Ubuntu ${release} (base-image/Dockerfile)." >&2
        status=1
    fi
    # Every image version (agentic-work-base:X.Y.Z, BASE_IMAGE_TAG=X.Y.Z, base-image/vX.Y.Z) must be current or next patch.
    images="$(grep -noE '(agentic-work-base:|BASE_IMAGE_TAG=|base-image/v)[0-9]+\.[0-9]+\.[0-9]+' "${page}" || true)"
    stale="$(grep -vE "[:=v](${version//./\\.}|${next//./\\.})\$" <<< "${images}" | grep . || true)"
    if [ -n "${stale}" ]; then
        echo "ERROR: ${page} names an image version other than ${version} (base-image/VERSION) or ${next}:" >&2
        echo "${stale}" >&2
        status=1
    fi
    if ! grep -qE "[:=v]${version//./\\.}\$" <<< "${images}"; then
        echo "ERROR: ${page} does not mention the current image version ${version} (base-image/VERSION)." >&2
        status=1
    fi
    [ "${status}" -eq 0 ] && echo "==> ${page} matches Ubuntu ${release} and image version ${version}."
    exit "${status}"

# The ADR index, the ADR statuses and the ADR range in README.md must match docs/adr/, and an ADR must
# not stay Proposed once a task or spec named in its status line has moved on (tpl-042). The settings
# table in README.md must match the rules in scripts/agent-config.sh (tpl-049).
check-docs-drift:
    #!/usr/bin/env bash
    set -euo pipefail
    index=docs/adr/README.md
    reader=scripts/agent-config.sh
    for f in "${index}" README.md "${reader}"; do
        [ -f "${f}" ] || { echo "ERROR: ${f} not found." >&2; exit 1; }
    done
    status=0
    error() { echo "ERROR: $*" >&2; status=1; }
    # First word of a document's "* **Status:** ..." line.
    keyword() { sed -n '/^\* \*\*Status:\*\*/{s/^\* \*\*Status:\*\* *\([A-Za-z]*\).*/\1/p;q;}' "$1"; }
    # One "<file> <status keyword>" line per index entry.
    listed="$(sed -nE 's/^[*-] \[[^]]*\]\((\.\/)?([0-9]{4}-[^)]*\.md)\)[^A-Za-z]*([A-Za-z]*).*/\2 \3/p' "${index}")"
    newest=""
    for adr in docs/adr/[0-9][0-9][0-9][0-9]-*.md; do
        name="${adr##*/}"
        [ -f "${adr}" ] && [ "${name}" != 0000-template.md ] || continue
        newest="${name%%-*}"
        state="$(keyword "${adr}")"
        case "${state}" in
            Proposed|Accepted|Deprecated|Superseded) ;;
            *) error "${adr} has the status '${state}': start its '* **Status:**' line with Proposed, Accepted, Deprecated or Superseded." ;;
        esac
        # Index: exactly one entry, with the same status keyword.
        entries="$(awk -v name="${name}" '$1 == name { print $2 }' <<< "${listed}")"
        count="$(awk -v name="${name}" '$1 == name { n++ } END { print n + 0 }' <<< "${listed}")"
        if [ "${count}" -eq 0 ]; then
            error "${index} does not list ${name}: add an entry with the status '${state}'."
        elif [ "${count}" -gt 1 ]; then
            error "${index} lists ${name} ${count} times: keep one entry."
        elif [ "${entries}" != "${state}" ]; then
            error "${index} says '${entries}' for ${name}, but ${adr} says '${state}': use the same status in both."
        fi
        [ "${state}" = Proposed ] || continue
        # Any status after `pending` counts, so the Worker sees this at `just handoff`, not at `just publish`.
        line="$(grep -m 1 '^\* \*\*Status:\*\*' "${adr}")"
        for id in $(grep -oE 'tpl-[0-9]+' <<< "${line}" | sort -u); do
            file="$(grep -rlE --include='*.md' "^id: *\"?${id}\"? *\$" tasks | head -n 1 || true)"
            [ -n "${file}" ] || { error "${adr} names ${id} in its status line, but tasks/ has no such task: correct the ID."; continue; }
            task="$(sed -n '/^status:/{s/^status: *"\{0,1\}\([a-z-]*\).*/\1/p;q;}' "${file}")"
            [ "${task}" = pending ] || error "${adr} is still Proposed, but ${id} is '${task}': update the status in ${adr} and ${index}."
        done
        for number in $(grep -oiE '(docs/specs/|spec )[0-9]{4}' <<< "${line}" | grep -oE '[0-9]{4}$' | sort -u); do
            file="$(find docs/specs -name "${number}-*.md" 2>/dev/null | head -n 1 || true)"
            [ -n "${file}" ] || { error "${adr} names spec ${number} in its status line, but docs/specs/ has no such spec: correct the number."; continue; }
            spec="$(keyword "${file}")"
            case "${spec}" in
                Approved|Implemented) error "${adr} is still Proposed, but ${file} is '${spec}': update the status in ${adr} and ${index}." ;;
            esac
        done
    done
    [ -n "${newest}" ] || { echo "ERROR: docs/adr/ has no ADRs." >&2; exit 1; }
    while read -r name _; do
        [ -z "${name}" ] || [ -f "docs/adr/${name}" ] || error "${index} lists ${name}, but docs/adr/${name} does not exist: remove or correct the entry."
    done <<< "${listed}"
    # README.md names the range as `ADR-0001` … `ADR-NNNN`.
    ranges="$(grep -noE 'ADR-0001`? *(…|\.\.\.?|–|-|to) *`?ADR-[0-9]{4}' README.md || true)"
    [ -n "${ranges}" ] || error "README.md has no ADR range: name it as \`ADR-0001\` … \`ADR-${newest}\`."
    while read -r range; do
        [ -z "${range}" ] || [ "${range##*-}" = "${newest}" ] \
            || error "README.md:${range%%:*}: the ADR range ends at ADR-${range##*-}, but the newest ADR is ADR-${newest}: update the range."
    done <<< "${ranges}"
    # Rows of the first table under the heading, each with its line number in front: "131| `version` | ...".
    heading="## Project Settings"
    table="$(awk -v heading="${heading}" '
        /^## / { inside = (index($0, heading) == 1) }
        inside && /^\|/ { if (++n > 2) print NR $0; next }
        n { exit }' README.md)"
    if [ -z "${table}" ]; then
        error "README.md has no settings table under '${heading}': restore it, or correct the heading in template.just."
    else
        # Values of the other types are described in words, so only their defaults are compared.
        problems="$(. "${reader}" && jq -Rnr --arg reader "${reader}" --arg heading "${heading}" "${_AGC_JQ}"'
            def quoted: "\u0027\(.)\u0027";
            def expected_values:
              if .type == "choice" then .choices | join(", ")
              elif .type != "integer" then null
              elif .min == .max then "\(.min)"
              else "\(.min) to \(.max)" end;
            def differs($row; $name; $actual; $expected):
              "README.md:\($row.line): \($row.key | quoted) has the \($name) \($actual | quoted), but \($reader) says \($expected | quoted): correct the row.";
            [rules[] | {key: (.path | join(".")), values: expected_values, default: (.default | if type == "string" then . else tojson end)}] as $keys
            | [inputs | [splits("(?<!\\\\)\\|") | gsub("`"; "") | gsub("^\\s+|\\s+$"; "")]
                | {line: .[0], key: .[1], values: .[2], default: .[3]}]
            # "the same" stands for the values of the row above.
            | reduce .[] as $row ([]; . + [$row + if $row.values == "the same" and . != [] then {values: .[-1].values} else {} end]) as $rows
            | ($keys[] | . as $key | [$rows[] | select(.key == $key.key)]
                | if length == 0 then
                    "README.md has no row for \($key.key | quoted) under \($heading | quoted), but \($reader) has the key: add one with "
                    + if $key.values then "the values \($key.values | quoted) and " else "" end + "the default \($key.default | quoted)."
                  elif length > 1 then
                    "README.md lists \($key.key | quoted) \(length) times (lines \(map(.line) | join(", "))): keep one row."
                  else .[0]
                    | (select($key.values and .values != $key.values) | differs(.; "values"; .values; $key.values)),
                      (select(.default != $key.default) | differs(.; "default"; .default; $key.default))
                  end),
              ($rows[] | select(.key as $key | any($keys[]; .key == $key) | not)
                | "README.md:\(.line): the settings table has a row for \(.key | quoted), but \($reader) has no such key: remove or correct the row.")
        ' <<< "${table}")" || error "could not compare the settings table in README.md with the rules in ${reader}."
        while IFS= read -r problem; do
            [ -z "${problem}" ] || error "${problem}"
        done <<< "${problems}"
    fi
    [ "${status}" -eq 0 ] && echo "==> ADR index, statuses and the README range match docs/adr/ (newest: ADR-${newest}), and the settings table matches ${reader}."
    exit "${status}"

# TEST_JOBS sets how many files run at a time (default: the number of cores, at most 12),
# TEST_SHARD=<k>/<n> runs only part k of n of the files, as the jobs of template-ci.yml do.
# Run the bats suite for the template's scripts and guardrails (tests/ is removed by init-project)
test-template:
    @bash ./scripts/template/test-template.sh tests

# Lint both Dockerfiles with hadolint
hadolint:
    @command -v hadolint >/dev/null 2>&1 || { echo "ERROR: hadolint not found in PATH (run inside devcontainer)." >&2; exit 1; }
    hadolint base-image/Dockerfile .devcontainer/Dockerfile

# Ensure .devcontainer/Dockerfile pins the same base image version that base-image/VERSION builds
check-image-pin:
    #!/usr/bin/env bash
    set -euo pipefail
    built="$(tr -d '[:space:]' < base-image/VERSION)"
    pinned="$(sed -n 's/^ARG BASE_IMAGE_TAG=//p' .devcontainer/Dockerfile | head -n 1)"
    if [ "${built}" != "${pinned}" ]; then
        echo "ERROR: .devcontainer/Dockerfile pins BASE_IMAGE_TAG='${pinned}' but base-image/VERSION is '${built}'." >&2
        exit 1
    fi

# ci.yml carries its own copy of the pins because derived projects no longer have base-image/.
# Ensure the just/taskmd pins in .github/workflows/ci.yml match the ARG pins in base-image/Dockerfile
check-ci-pins:
    #!/usr/bin/env bash
    set -euo pipefail
    status=0
    for name in JUST_VERSION JUST_SHA256_AMD64 TASKMD_VERSION TASKMD_SHA256_AMD64; do
        image="$(sed -n "s/^ARG ${name}=//p" base-image/Dockerfile | head -n 1)"
        ci="$(sed -n "s/^ *${name}: *\"\{0,1\}\([^\"]*\)\"\{0,1\} *$/\1/p" .github/workflows/ci.yml | head -n 1)"
        if [ -z "${image}" ] || [ "${image}" != "${ci}" ]; then
            echo "ERROR: ${name} is '${ci}' in .github/workflows/ci.yml but '${image}' in base-image/Dockerfile." >&2
            status=1
        fi
    done
    exit "${status}"

# CI passes the PR's base tip or the pre-push commit; locally the default compares against the merge-base with origin/main.
# Both versions are read from commits (<base>'s merge-base and HEAD), so uncommitted edits never change the verdict.
# Fail if base-image/ changed since <base> without a strictly increasing base-image/VERSION (`sort -V`)
check-image-version-bump base="origin/main":
    #!/usr/bin/env bash
    set -euo pipefail
    base={{quote(base)}}
    ref="$(git merge-base "${base}" HEAD 2>/dev/null || echo "${base}")"
    changed="$(git diff --name-only "${ref}" HEAD -- base-image)"
    [ -n "${changed}" ] || { echo "base-image/ unchanged since ${ref}."; exit 0; }
    old="$(git show "${ref}:base-image/VERSION" 2>/dev/null | tr -d '[:space:]' || true)"
    new="$(git show HEAD:base-image/VERSION 2>/dev/null | tr -d '[:space:]' || true)"
    if [ -z "${new}" ]; then
        echo "ERROR: base-image/ changed but HEAD has no (or an empty) base-image/VERSION." >&2
        exit 1
    fi
    if [ -z "${old}" ]; then
        echo "base-image/VERSION is new (${new}); nothing to compare against."
        exit 0
    fi
    highest="$(printf '%s\n%s\n' "${old}" "${new}" | sort -V | tail -n 1)"
    if [ "${new}" = "${old}" ] || [ "${highest}" != "${new}" ]; then
        echo "ERROR: base-image/ changed but base-image/VERSION did not strictly increase (${old} -> ${new}):" >&2
        echo "${changed}" | sed 's/^/  /' >&2
        echo "Bump base-image/VERSION and BASE_IMAGE_TAG in .devcontainer/Dockerfile (see ADR-0004)." >&2
        exit 1
    fi
    echo "base-image/VERSION bumped ${old} -> ${new}."

# Read-only; run it on the branch of the release PR. The human tags on the host after the merge, with
# scripts/template/release-template.sh (see README.md).
# Check whether the template can be released as <version>, and list open work for the human
release-check version:
    @bash scripts/template/release-check.sh {{quote(version)}}

# ------------------------------------------------------------------------------
# Template-scoped taskmd dispatch: tasks/001 stays pending in this repo forever (it exists for
# derived projects), so plain `just next` / `just tracks` would always recommend it first.
# ------------------------------------------------------------------------------

# Recommend the next unblocked template-maintenance (tpl-*) task
next-template:
    taskmd next --filter tag=template-maintenance

# Show conflict-free parallel tracks for template-maintenance (tpl-*) tasks only
tracks-template:
    taskmd tracks --filter tag=template-maintenance

# ------------------------------------------------------------------------------
# Derived-project initialization (run as the first step of tasks/001)
# ------------------------------------------------------------------------------

# Strip template-only files from a project created from AgenticWork_Base (delete-only, ADR-0007)
init-project:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ ! -f .agentic-template ]; then
        echo "ERROR: .agentic-template marker not found; this project is already initialized (or not a template copy)." >&2
        exit 1
    fi
    origin="$(git remote get-url origin 2>/dev/null || true)"
    if printf '%s\n' "${origin}" | grep -Eiq '(^|[/:])AgenticWork_Base(\.git)?/?$'; then
        echo "ERROR: origin is '${origin}': refusing to strip the AgenticWork_Base template itself." >&2
        exit 1
    fi
    tag="$(sed -n 's/^ARG BASE_IMAGE_TAG=//p' .devcontainer/Dockerfile | head -n 1)"
    [ -n "${tag}" ] || { echo "ERROR: could not read ARG BASE_IMAGE_TAG from .devcontainer/Dockerfile." >&2; exit 1; }
    version="$(sed -n 's/^version=//p' .agentic-template)"
    if [[ ! "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "ERROR: .agentic-template needs exactly one line version=X.Y.Z (the template release), but has '${version}'." >&2
        exit 1
    fi
    project="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")"

    echo "==> Removing template-only paths..."
    for path in \
        base-image \
        .github/workflows/template-ci.yml \
        .github/workflows/base-image.yml \
        .github/rulesets/template-main.json \
        .github/rulesets/template-base-image-tags.json \
        .github/rulesets/template-release-tags.json \
        .github/rulesets/template-tag-creation.json \
        scripts/build-base-image.sh \
        scripts/build-base-image.ps1 \
        scripts/template \
        explainer \
        docs/reviews \
        docs/specs/0001-agent-published-prs.md \
        docs/specs/0002-agent-agnostic-guards.md \
        docs/specs/0003-project-configuration.md \
        docs/specs/0004-host-assistant-modes.md \
        tasks/template-repo-task \
        tasks/.worklogs \
        tests; do
        if [ -e "${path}" ]; then
            rm -rf -- "${path}"
            echo "    removed ${path}"
        fi
    done

    echo "==> Rewriting .github/dependabot.yml (github-actions only)..."
    cat > .github/dependabot.yml <<'EOF'
    version: 2

    # Proposes SHA bumps for the pinned GitHub Actions. The base image is built from
    # AgenticWork_Base at the tag pinned by BASE_IMAGE_TAG in .devcontainer/Dockerfile.
    updates:
      - package-ecosystem: "github-actions"
        directory: "/"
        schedule:
          interval: "weekly"
        commit-message:
          prefix: "chore(ci)"
    EOF

    echo "==> Writing README.md stub..."
    cat > README.md <<EOF
    # ${project}

    > TODO (Task 001): describe what this project does.

    ## Getting Started

    This project runs inside the AgenticWork DevContainer, built \`FROM agentic-work-base:${tag}\`.
    On a fresh machine, build that base image once from the template repository at the pinned tag:

    \`\`\`bash
    git clone --branch base-image/v${tag} --depth 1 https://github.com/mLuca/AgenticWork_Base.git
    cd AgenticWork_Base && ./scripts/build-base-image.sh   # or scripts/build-base-image.ps1 on Windows
    \`\`\`

    Then open this repository in its DevContainer and run \`just check\`.

    ## Workflow

    See [AGENTS.md](./AGENTS.md), [docs/architecture.md](./docs/architecture.md), and the ADRs in
    [docs/adr/](./docs/adr/). Start with [tasks/001-configure-project-toolchain.md](./tasks/001-configure-project-toolchain.md).

    ---

    Created from [AgenticWork_Base](https://github.com/mLuca/AgenticWork_Base) \`v${version}\` or later, initialized on $(date +%F).
    EOF

    # Last: once these are gone the template recipes (and this guard) disappear for good.
    rm -f -- template.just .agentic-template
    echo "    removed template.just"
    echo "    removed .agentic-template"
    echo "==> Done. Review with 'git status', then commit (e.g. 'chore: initialize project from AgenticWork_Base')."
