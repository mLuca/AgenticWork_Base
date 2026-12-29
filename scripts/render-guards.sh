#!/usr/bin/env bash
# Renders the agents' deny rules from .agents/guards.json (ADR-0013 Decision 1, spec 0002 §4.3).
#
#   bash scripts/render-guards.sh <target>     prints one rule file to stdout
#   bash scripts/render-guards.sh --write      writes every committed rule file: .claude/settings.json and,
#                                              if base-image/ exists, the image's files in base-image/guards/
#
#   claude-managed       Claude Code's managed settings (container rules)
#   claude-repo          .claude/settings.json with its permissions.deny replaced (host rules)
#   codex-requirements   Codex's requirements.toml (container rules, and no background daemon)
#   codex-rules          the same rules as a .rules file, which `codex execpolicy check` can read
#   agy                  agy's deny rules (container rules); replace @WORKSPACE_DIR@ with the workspace path
#
# Run it with --write after changing the source; tests/render-guards.bats fails while a file differs.
# Needs jq. Exit codes: 0 done, 1 error.
set -euo pipefail

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="${ROOT}/.agents/guards.json"
CLAUDE_SETTINGS="${ROOT}/.claude/settings.json"

# Writes the committed rule files. Everything is rendered before the first file changes, so a rule that
# one CLI can't express never leaves the files half updated.
write_all() {
    local files=(claude-repo:.claude/settings.json) entry file tmp
    if [ -d "${ROOT}/base-image" ]; then
        files+=(
            claude-managed:base-image/guards/claude-managed-settings.json
            codex-requirements:base-image/guards/codex-requirements.toml
            agy:base-image/guards/agy-permissions.json
        )
    fi
    tmp="$(mktemp -d)"
    # shellcheck disable=SC2064 # expand now: tmp is local
    trap "rm -rf -- '${tmp}'" EXIT
    for entry in "${files[@]}"; do
        bash "${BASH_SOURCE[0]}" "${entry%%:*}" > "${tmp}/${entry%%:*}" || die "nothing written."
    done
    for entry in "${files[@]}"; do
        file="${entry#*:}"
        mkdir -p "$(dirname "${ROOT}/${file}")"
        cat "${tmp}/${entry%%:*}" > "${ROOT}/${file}"
        printf 'wrote %s\n' "${file}"
    done
}

[ "$#" -eq 1 ] || die "usage: render-guards.sh claude-managed|claude-repo|codex-requirements|codex-rules|agy|--write"
target="$1"
if [ "${target}" = --write ]; then
    write_all
    exit 0
fi
case "${target}" in
    claude-managed) cli=claude scope=container ;;
    claude-repo) cli=claude scope=host ;;
    codex-requirements | codex-rules) cli=codex scope=container ;;
    agy) cli=agy scope=container ;;
    *) die "unknown target '${target}' (claude-managed, claude-repo, codex-requirements, codex-rules, agy, --write)" ;;
esac
command -v jq >/dev/null 2>&1 || die "jq not found in PATH."
[ -f "${SOURCE}" ] || die "${SOURCE} not found."

# Prints {command: [words]} and {file: name} objects for this CLI and scope. A misspelled scope or CLI
# name would silently drop a rule or its reason, so both are checked first.
# shellcheck disable=SC2016 # $cli, $scope, ... are jq variables
items="$(jq -c --arg cli "${cli}" --arg scope "${scope}" '
    def known($allowed; $what): . as $r
        | ($what - $allowed)[] | error("rule \($r.id): unknown name \(.) (expected: \($allowed | join(", ")))");
    (.rules[] | known(["container", "host"]; .scope),
                known(["claude", "codex", "agy"]; ((.not_expressible // {}) + (.known_gaps // {}) | keys))),
    (.rules[]
        | select(.scope | index($scope))
        | select((.not_expressible // {}) | has($cli) | not)
        | . as $r
        | ([(.commands // [])[] | {command: .}] + [(.files // [])[] | {file: .}]) as $items
        | if $cli != "claude" and any($items[]; (.command // [.file]) | any(contains("*")))
             or $cli == "codex" and any($items[]; has("file"))
             or $items == []
          then error("rule \($r.id): \($cli) can'\''t express it; give the reason in its not_expressible.\($cli)")
          else $items[] + {why: $r.why} end)' "${SOURCE}")" || die "could not render ${target} from ${SOURCE}."
[ -n "${items}" ] || die "no rules for ${target} in ${SOURCE}."

case "${target}" in
    claude-*)
        # A pattern with `*` at the end of a word needs no second form. `//` anchors a Read pattern at
        # the filesystem root, so it also covers the main checkout above a worktree.
        deny="$(jq -s '[.[]
            | if .file then "Read(//**/\(.file))"
              else (.command | join(" ")) as $c
                  | if $c | endswith("*") then "Bash(\($c))" else "Bash(\($c))", "Bash(\($c) *)" end
              end]' <<<"${items}")"
        base='{}'
        if [ "${target}" = claude-repo ] && [ -f "${CLAUDE_SETTINGS}" ]; then base="$(cat "${CLAUDE_SETTINGS}")"; fi
        # shellcheck disable=SC2016 # $deny is a jq variable
        jq --argjson deny "${deny}" '.permissions.deny = $deny' <<<"${base}"
        ;;
    agy)
        # read_file covers only agy's own file tool, so each file also gets rules for `cat`.
        jq -s '{permissions: {deny: [.[]
            | if .file then "read_file(@WORKSPACE_DIR@/\(.file))",
                  "command(cat \(.file))", "command(cat ./\(.file))", "command(cat @WORKSPACE_DIR@/\(.file))"
              else "command(\(.command | join(" ")))" end]}}' <<<"${items}"
        ;;
    codex-requirements)
        # JSON strings are valid TOML basic strings and Starlark strings.
        cat <<'EOF_TOML'
# Generated from .agents/guards.json by scripts/render-guards.sh; do not edit.

# No background daemon (ADR-0010). It would do the agent's work with the environment of the first session,
# so a Herdr pane could get the credential forwarding variables of a VS Code terminal.
# This is a guard, not a preference about updates.
[features]
daemon_auto_start = false
daemon_updates = false

[rules]
prefix_rules = [
EOF_TOML
        jq -r '"  { pattern = [\(.command | map("{ token = \(tojson) }") | join(", "))], decision = \"forbidden\", justification = \(.why | tojson) },"' <<<"${items}"
        printf ']\n'
        ;;
    codex-rules)
        printf '# Generated from .agents/guards.json by scripts/render-guards.sh; do not edit.\n'
        jq -r '"prefix_rule(pattern = [\(.command | map(tojson) | join(", "))], decision = \"forbidden\", justification = \(.why | tojson))"' <<<"${items}"
        ;;
esac
