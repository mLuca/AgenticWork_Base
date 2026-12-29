#!/usr/bin/env bash
# Idempotent runtime initializer for AgenticWork devcontainers.
# Why this runs at container creation (not only in Dockerfile):
#   ~/.gemini, ~/.claude, and ~/.codex are mounted as per-project Docker volumes
#   so CLI auth survives container rebuilds while staying isolated between projects.
#   Mounting volumes masks files written into those directories at image build time,
#   so this script wires global skill symlinks, default container-safe settings,
#   and Herdr integrations at container startup.
# (Git hooks are activated by includeIf rules in the image's /etc/gitconfig, not here; see ADR-0009.)
set -euo pipefail

WORKSPACE_DIR="${1:-$(pwd)}"

echo "==> [agent-container-init] Wiring global curated Superpowers skills..."
mkdir -p \
  "${HOME}/.agents/skills" \
  "${HOME}/.claude/skills" \
  "${HOME}/.gemini/config/skills" \
  "${HOME}/.gemini/antigravity-cli" \
  "${HOME}/.codex"

# Source of the curated skills; overridable so tests can use a fixture instead of the image path.
AGENT_SKILLS_DIR="${AGENT_SKILLS_DIR:-/opt/agent-skills}"
if [ -d "${AGENT_SKILLS_DIR}" ]; then
  for skill_path in "${AGENT_SKILLS_DIR}"/*; do
    [ -e "${skill_path}" ] || continue
    skill_name="$(basename "${skill_path}")"
    ln -sfn "${skill_path}" "${HOME}/.agents/skills/${skill_name}"
    ln -sfn "${skill_path}" "${HOME}/.claude/skills/${skill_name}"
    ln -sfn "${skill_path}" "${HOME}/.gemini/config/skills/${skill_name}"
  done
fi

echo "==> [agent-container-init] Converging container-safe default agent configs..."
# These configs live in persistent per-project volumes, so they are converged on every run
# instead of seeded once: a newer image must be able to deliver new managed defaults to an
# existing project. Policy: managed deny rules are always merged in (union, user rules kept);
# managed scalar defaults are added only when the key is missing, so user choices win.

# 1. Antigravity CLI (agy): disable nested Linux sandbox inside Docker; allow autonomous runs
#    with best-effort deny rules. agy has no system-wide rules file, so the image ships the rules
#    rendered from .agents/guards.json (ADR-0013), and this script merges them into the user settings.
#    `command(...)` rules match by literal token prefix, so these are soft defense-in-depth (the
#    pre-push hook and GitHub branch protection are the real guards). `read_file(...)` takes only
#    absolute paths, so the rules hold a placeholder that the workspace path replaces here.
AGY_RULES_FILE="${AGY_RULES_FILE:-/etc/agentic-work/agy-permissions.json}"   # overridable for tests
AGY_SETTINGS="${HOME}/.gemini/antigravity-cli/settings.json"
# Without usable rules, stop: seeding an empty deny list would look like a protected agy.
# shellcheck disable=SC2016  # $ws is a jq variable, not a shell expansion
if [ ! -f "${AGY_RULES_FILE}" ] || ! AGY_MANAGED="$(jq -es --arg ws "$(realpath -ms -- "${WORKSPACE_DIR}")" '
    .[0].permissions.deny
    | if type == "array" and length > 0 and all(.[]; type == "string") then . else error("no deny rules") end
    | {agentMode: "auto", enableTerminalSandbox: false, toolPermission: "always-proceed",
       permissions: {deny: map(split("@WORKSPACE_DIR@") | join($ws))}}' "${AGY_RULES_FILE}")"; then
  echo "ERROR: ${AGY_RULES_FILE} is missing or holds no valid agy deny rules; rebuild the base image." >&2
  exit 1
fi
# shellcheck disable=SC2016  # $m and $d are jq variables, not shell expansions
AGY_MERGE='($m | del(.permissions)) + .
  | .permissions = ((.permissions // {})
      | .deny = ((.deny // []) as $d
          | $d + [$m.permissions.deny[] | select(. as $r | $d | any(.[]; . == $r) | not)]))'
# `jq -e` fails on empty or whitespace-only input (jq alone exits 0 with no output there), so a
# truncated file takes the backup + reseed branch instead of being replaced by an empty file.
if [ -f "${AGY_SETTINGS}" ] \
  && jq -e --argjson m "${AGY_MANAGED}" "${AGY_MERGE}" "${AGY_SETTINGS}" > "${AGY_SETTINGS}.tmp" 2>/dev/null; then
  mv "${AGY_SETTINGS}.tmp" "${AGY_SETTINGS}"
else
  rm -f "${AGY_SETTINGS}.tmp"
  if [ -f "${AGY_SETTINGS}" ]; then
    backup="${AGY_SETTINGS}.invalid-$(date +%Y%m%d%H%M%S)"
    mv "${AGY_SETTINGS}" "${backup}"
    echo "    WARNING: ${AGY_SETTINGS} could not be merged (invalid JSON?); moved to ${backup} and reseeded." >&2
  fi
  jq . <<<"${AGY_MANAGED}" > "${AGY_SETTINGS}"
fi

# 2. OpenAI Codex CLI: disable nested sandbox inside Docker; avoid interactive stalls. The update dialog
#    is one: the image pins the version, and Herdr shows a pane that waits in the dialog as `blocked`.
#    TOML has no jq equivalent here, so each managed key is prepended (top-level keys must precede
#    any [table]) only when the top-level section of config.toml does not already set it.
CODEX_CONFIG="${HOME}/.codex/config.toml"
CODEX_MANAGED='approval_policy = "never"
sandbox_mode = "danger-full-access"
check_for_update_on_startup = false'
touch "${CODEX_CONFIG}"
codex_top="$(awk '/^[[:space:]]*\[/{exit} {print}' "${CODEX_CONFIG}")"
codex_missing=""
while IFS= read -r line; do
  key="${line%% =*}"
  grep -Eq "^[[:space:]]*${key}[[:space:]]*=" <<<"${codex_top}" || codex_missing+="${line}"$'\n'
done <<<"${CODEX_MANAGED}"
if [ -n "${codex_missing}" ]; then
  {
    echo "# Container-safe autonomous defaults managed by agent-container-init (the devcontainer itself is"
    echo "# the sandbox boundary). Edit a value to override it; deleted keys are re-added on the next start."
    printf '%s' "${codex_missing}"
    if [ -s "${CODEX_CONFIG}" ]; then echo; cat "${CODEX_CONFIG}"; fi
  } > "${CODEX_CONFIG}.tmp"
  mv "${CODEX_CONFIG}.tmp" "${CODEX_CONFIG}"
fi

echo "==> [agent-container-init] Installing Herdr agent integrations..."
if command -v herdr >/dev/null 2>&1; then
  for integration in antigravity-cli claude codex; do
    herdr integration install "${integration}" >/dev/null 2>&1 \
      || echo "    Note: 'herdr integration install ${integration}' skipped or already configured."
  done
fi

echo "==> [agent-container-init] Wiring workspace adapters in ${WORKSPACE_DIR}..."

# Loud, non-fatal: the workspace is a bind mount of the host folder, and some hosts (Windows
# without Developer Mode) do not allow creating symlinks there. Only this link is tolerated
# (tpl-011); every other step keeps failing loudly.
warn_workspace_symlink() {
  cat >&2 <<EOF

############################################################################################
WARNING: could not create the workspace link .claude/skills -> ../.agents/skills
  in ${WORKSPACE_DIR}
  Why:    the host folder behind this bind mount does not allow symlinks. On Windows this
          usually means Developer Mode is off (ln said: ${1:-unknown error}).
  Impact: Claude Code in this workspace will NOT load the repo skills in .agents/skills.
          Everything else in the container works.
  Fix:    on Windows, turn on Developer Mode (Settings > System > For developers >
          Developer Mode), or keep the clone in the WSL2 filesystem instead of NTFS.
          Then rebuild the container, or rerun: bash .devcontainer/post-create.sh
############################################################################################

EOF
}

link_workspace_skills() {
  local claude_dir="${WORKSPACE_DIR}/.claude" target="../.agents/skills" link staging err
  link="${claude_dir}/skills"
  # Already correct: no probe, no relink.
  if [ -L "${link}" ] && [ "$(readlink "${link}")" = "${target}" ]; then
    return 0
  fi
  mkdir -p "${claude_dir}"
  # The staging link is also the probe: if the filesystem refuses symlinks, nothing has been
  # touched yet, and an existing artifact (e.g. a plain-text Windows "symlink") stays in place.
  staging="${claude_dir}/.skills.staging.$$"
  if ! err="$(ln -s "${target}" "${staging}" 2>&1)"; then
    rm -f "${staging}" 2>/dev/null || true
    warn_workspace_symlink "${err}"
    return 0
  fi
  # A directory artifact cannot be renamed over; remove it only now that a link is ready.
  if [ -d "${link}" ] && [ ! -L "${link}" ]; then
    rm -rf "${link}"
  fi
  if ! err="$(mv -fT "${staging}" "${link}" 2>&1)"; then
    rm -f "${staging}" 2>/dev/null || true
    warn_workspace_symlink "${err}"
  fi
  return 0
}

if [ -d "${WORKSPACE_DIR}/.agents/skills" ]; then
  link_workspace_skills
fi

# safe_dir_covers <path> <values>: true when one of the newline-separated safe.directory values
# lets git trust <path>. Mirrors git (2.46+): `*` trusts everything, a value ending in `/*` is a
# path prefix (`/workspaces/*` covers `/workspaces/a` and `/workspaces/a/b`, but neither
# `/workspaces` nor `/workspaces-other/a`), and any other value matches only itself.
safe_dir_covers() {
  local path="$1" value
  while IFS= read -r value; do
    [ -n "${value}" ] || continue
    case "${value}" in
      "*") return 0 ;;
      */\*) [[ "${path}" == "${value%\*}"?* ]] && return 0 ;;
      *) [ "${path}" = "${value}" ] && return 0 ;;
    esac
  done <<<"$2"
  return 1
}

# Allow git operations cleanly inside mounted workspaces (uses -e to support both repos and git worktrees).
# Images >= 0.2.4 trust /workspaces/* in the root-owned /etc/gitconfig, which VS Code cannot replace
# (tpl-015, ADR-0009 update). The global entry remains a fallback for older base images and for
# workspaces outside /workspaces/; it is skipped when the system config already covers the workspace.
if [ -e "${WORKSPACE_DIR}/.git" ]; then
  # No explicit --system/--global: `git config --system` reads /etc/gitconfig even under
  # GIT_CONFIG_NOSYSTEM, while git's ownership check does not. Reading without a scope applies
  # git's own rules; keep only the scopes git trusts for safe.directory (never repo-local config).
  # Run from / so no repository's local config is consulted.
  known_safe_dirs="$(git -C / config --show-scope --get-all safe.directory 2>/dev/null \
    | awk -F '\t' '$1 == "system" || $1 == "global" || $1 == "command" { sub(/^[^\t]*\t/, ""); print }' \
    || true)"
  if ! safe_dir_covers "${WORKSPACE_DIR}" "${known_safe_dirs}"; then
    git config --global --add safe.directory "${WORKSPACE_DIR}"
  fi
fi

# Persist bash history in the dedicated per-project history volume if available.
# PROMPT_COMMAND is chained (not overwritten) so shell integrations that hook it keep working, and the
# guard keeps a second run from adding `history -a` twice. The variable must not be exported: VS Code sets
# it to one of its own functions, and a Herdr server started in that terminal would pass the name on to
# its panes, but not the function. `export -n` is needed because VS Code can start the shell with the
# variable already exported.
# shellcheck disable=SC2016  # literal lines of .bashrc
PROMPT_LINE='case ";${PROMPT_COMMAND:-};" in *";history -a;"*|*"; history -a;"*) ;; *) PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}" ;; esac; export -n PROMPT_COMMAND'
# Written by base images <= 0.2.0 (overwrites the hook) and 0.2.1 to 0.2.5 (exports the variable).
# shellcheck disable=SC2016  # literal lines of .bashrc
OLD_PROMPT_LINES=(
  "export PROMPT_COMMAND='history -a'"
  'case ";${PROMPT_COMMAND:-};" in *";history -a;"*|*"; history -a;"*) ;; *) export PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}" ;; esac'
)
if [ -f "${HOME}/.bashrc" ]; then
  for old_line in "${OLD_PROMPT_LINES[@]}"; do
    if grep -Fxq -- "${old_line}" "${HOME}/.bashrc"; then
      awk -v old="${old_line}" -v new="${PROMPT_LINE}" '$0 == old {print new; next} {print}' \
        "${HOME}/.bashrc" > "${HOME}/.bashrc.tmp"
      mv "${HOME}/.bashrc.tmp" "${HOME}/.bashrc"
    fi
  done
fi
if [ -d "${HOME}/.local/share/bash-history" ] && ! grep -q "HISTFILE=.*/bash-history" "${HOME}/.bashrc" 2>/dev/null; then
  # A line replaced above is not added a second time.
  if grep -Fxq -- "${PROMPT_LINE}" "${HOME}/.bashrc" 2>/dev/null; then PROMPT_LINE=""; fi
  {
    echo ""
    echo "# Persistent container shell history"
    # shellcheck disable=SC2016  # literal line written into .bashrc
    echo 'export HISTFILE="${HOME}/.local/share/bash-history/.bash_history"'
    if [ -n "${PROMPT_LINE}" ]; then echo "${PROMPT_LINE}"; fi
  } >> "${HOME}/.bashrc"
fi

echo "==> [agent-container-init] Done."
