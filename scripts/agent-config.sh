#!/usr/bin/env bash
# Reader and validator of the project configuration, .agenticwork.json (spec 0003 §4.1, §4.2; ADR-0014).
#
# As a command:
#   agent-config.sh get <key>           print a value from main as last synced, e.g. `get pr.max_open`
#   agent-config.sh validate [<file>]   check the working tree's .agenticwork.json (which is optional), or <file>
#
# As a library it defines functions and only notes which version of the reader was loaded:
#   . "$(dirname "${BASH_SOURCE[0]}")/agent-config.sh"
#   AGC_RETRY=("<script in scripts/>" "<argument>"...)   # optional: the running command, for messages
#   limit="$(agc_get pr.max_open)"
#   tier="$(agc_sync_tier)"                              # only for the fetch that syncs main
#
# `get` never reads the working tree or the current branch, so a branch can't change the rules it is
# checked against. A missing file or key gives the built-in default; an array prints one entry per line.
# Both commands refuse the whole file for any unknown key, wrong type or value out of range, and for
# captain.allowed without the approval gate (spec 0004 §4.8, ADR-0015). The settings come from main but
# the reader from this checkout, so after a merge that adds a key an older checkout refuses them too.
# That stays an error; the message then names the cause and a way out that works.
#
# Functions return 1 on every error and never exit. Values go to stdout, messages to stderr.

AGC_FILE=".agenticwork.json"
AGC_RETRY=()

# This file and its version, noted now: a sync can replace the file while the script is running. Without a
# version no other reader counts as a different one, which is the strict side.
_AGC_READER="scripts/agent-config.sh"
_AGC_DIR="${BASH_SOURCE[0]%/*}"
[ "${_AGC_DIR}" != "${BASH_SOURCE[0]}" ] || _AGC_DIR=.
_AGC_DIR="$(CDPATH='' cd -- "${_AGC_DIR}" && pwd)"
_AGC_VERSION="$(git hash-object --no-filters -- "${_AGC_DIR}/agent-config.sh" 2>/dev/null)" || _AGC_VERSION=""

# The schema: every key with its type, range and built-in default, and the functions that apply it.
# shellcheck disable=SC2016 # $name is jq's
_AGC_JQ='
def rules:
  ["agy", "claude", "codex", "shell"] as $clis | [
    {path: ["version"],                  type: "integer", min: 1, max: 1,     default: 1},
    {path: ["agents", "worker"],         type: "choice",  choices: $clis,     default: "claude"},
    {path: ["agents", "reviewer"],       type: "choice",  choices: $clis,     default: "codex"},
    {path: ["pr", "max_open"],           type: "integer", min: 1, max: 5,     default: 2},
    {path: ["pr", "ready_on_green"],     type: "boolean",                     default: true},
    {path: ["pr", "ci_timeout_minutes"], type: "integer", min: 1, max: 9999,  default: 50},
    {path: ["pr", "gate_paths"],         type: "paths",                       default: []},
    {path: ["verify", "timeout_seconds"], type: "integer", min: 1, max: 86400, default: 600},
    {path: ["github", "tier"],           type: "integer", min: 0, max: 2,     default: 2},
    {path: ["github", "merge_gate"],     type: "choice",  choices: ["approval", "human"], default: "human"},
    {path: ["captain", "allowed"],       type: "boolean",                     default: false}
  ];

# Repository-relative, one optional trailing slash. Any other empty, "." or ".." segment would never
# match a changed file. Control characters would break the one-path-per-line output.
def valid_path:
  type == "string"
  and (explode | all(. >= 32 and . != 127))
  and (rtrimstr("/") | split("/") | length > 0 and all(. != "" and . != "." and . != ".."));

# What is wrong with the value, if anything.
def value_problems($rule):
  if $rule.type == "integer" then
    if type == "number" and . == floor and . >= $rule.min and . <= $rule.max then empty
    elif $rule.min == $rule.max then "must be \($rule.min), not \(tojson)"
    else "must be an integer from \($rule.min) to \($rule.max), not \(tojson)" end
  elif $rule.type == "boolean" then
    if type == "boolean" then empty else "must be true or false, not \(tojson)" end
  elif $rule.type == "choice" then
    . as $value
    | if any($rule.choices[]; . == $value) then empty
      else "must be one of \($rule.choices | join(", ")), not \(tojson)" end
  elif type != "array" then "must be an array of paths, not \(tojson)"
  else
    .[] | select(valid_path | not)
    | "invalid path \(tojson) (use a path relative to the repository root, without empty, . or .. segments)"
  end;

def problems($path):
  first((rules[] | select(.path == $path)), null) as $rule
  | (if $path == [] then "the top level" else $path | join(".") | tojson end) as $name
  | if $rule != null then "\($name): \(value_problems($rule))"
    elif any(rules[]; .path[:$path | length] == $path) | not then "\($name): unknown key"
    elif type != "object" then "\($name): must be an object"
    else to_entries[] | .key as $key | .value | problems($path + [$key]) end;

# The value at the rest of the path, or the default of the rule; nothing if it is invalid by itself.
def sound($rule; $path):
  if $path == [] then select([value_problems($rule)] == [])
  elif type != "object" then empty
  elif has($path[0]) | not then $rule.default
  else .[$path[0]] | sound($rule; $path[1:]) end;

def sound_key($key):
  first(rules[] | select(.path | join(".") == $key)) as $rule | sound($rule; $rule.path);

# Rules across two keys. They only speak when both values are valid by themselves: otherwise problems
# already names the cause, and a second message would mislead.
def pair_problems:
  sound_key("captain.allowed") as $allowed
  | sound_key("github.merge_gate") as $gate
  | select($allowed and $gate != "approval")
  | "\"captain.allowed\": can be true only if \"github.merge_gate\" is \"approval\", not \($gate | tojson)";

# The value or its default; only for a config without problems.
def effective($rule):
  getpath($rule.path)
  | if . == null then $rule.default else . end
  | if $rule.type == "integer" then floor
    elif $rule.type == "paths" then map(rtrimstr("/"))
    else . end;

def effective_key($key):
  first(rules[] | select(.path | join(".") == $key)) as $rule | effective($rule);
'

_agc_error() {
    printf 'ERROR: %s\n' "$*" >&2
    return 1
}

_agc_require_jq() {
    command -v jq >/dev/null 2>&1 || _agc_error "jq not found in PATH; it is needed to read ${AGC_FILE} (run inside the devcontainer)."
}

# _agc_check <label> <json>: report every problem of the config, naming its key.
_agc_check() {
    local label="$1" found line
    found="$(jq -rs "${_AGC_JQ}"'
        if length == 1 then .[0] | problems([]), pair_problems else "must hold exactly one JSON object" end' <<<"$2" 2>&1)" \
        || { _agc_error "${label}: not valid JSON: ${found}"; return 1; }
    [ -n "${found}" ] || return 0
    while IFS= read -r line; do
        printf 'ERROR: %s: %s\n' "${label}" "${line}" >&2
    done <<<"${found}"
    return 1
}

# The ref that stands for main as last synced: origin's, else the local one; nothing without either.
_agc_main_ref() {
    local ref
    for ref in refs/remotes/origin/main refs/heads/main; do
        if git show-ref --verify --quiet "${ref}"; then
            printf '%s\n' "${ref}"
            return 0
        fi
    done
}

# _agc_config_at <ref>: print the config on it; `{}` without a ref or without the file on it.
_agc_config_at() {
    local entry=""
    # --full-tree: the path is relative to the root, whatever the current directory is.
    if [ -n "$1" ]; then entry="$(git ls-tree --full-tree "$1" -- "${AGC_FILE}")" || return 1; fi
    if [ -n "${entry}" ]; then git cat-file blob "$1:${AGC_FILE}"; else printf '{}\n'; fi
}

# _agc_value <valid config> <key>: print the key's value or default.
_agc_value() {
    jq -r --arg key "$2" "${_AGC_JQ}"' effective_key($key) | if type == "array" then .[] else . end' <<<"$1"
}

# _agc_other_reader <ref>: whether the reader on <ref> is known to differ from the running one.
_agc_other_reader() {
    local theirs
    [ -n "${_AGC_VERSION}" ] && theirs="$(git rev-parse --verify --quiet "$1:${_AGC_READER}")" \
        && [ "${theirs}" != "${_AGC_VERSION}" ]
}

# Path of the worktree that has main checked out and exists here; nothing without one.
_agc_main_tree() {
    local field path=""
    while IFS= read -r -d '' field; do
        case "${field}" in
            "worktree "*) path="${field#worktree }" ;;
            "branch refs/heads/main") [ ! -d "${path}" ] || printf '%s\n' "${path}" ;;
        esac
    done < <(git worktree list --porcelain -z)
}

# _agc_command <word>...: one line to paste into a shell, quoted only where needed.
_agc_command() {
    local word line=""
    for word in "$@"; do
        [[ "${word}" =~ ^[A-Za-z0-9_./:@%+=,-]+$ ]] || word="${word@Q}"
        line+=" ${word}"
    done
    printf '%s' "${line# }"
}

# _agc_way_out <ref> <key> [sync]: after the settings on <ref> were refused, say how to go on if its reader
# is another one. Without that the settings themselves are wrong, and there is nothing to add.
# `sync`: the fetch of a sync was refused, so syncing first is no way out.
_agc_way_out() {
    local ref="$1" key="$2" sync="${3:-}" tree top
    local -a retry=("${AGC_RETRY[@]}")
    _agc_other_reader "${ref}" || return 0
    [ "${#retry[@]}" -gt 0 ] || retry=(agent-config.sh get "${key}")
    tree="$(_agc_main_tree)"
    printf '==> Cause: these settings are read by %s, which is not the version on %s. A newer version may know them.\n' \
        "${_AGC_DIR}/agent-config.sh" "${ref}"
    if [ -z "${sync}" ] && [ -n "${tree}" ] && [ "${_AGC_DIR}" -ef "${tree}/scripts" ]; then
        printf '==> Way out: sync main, then run the same command again:\n    cd %s && just sync-main\n' "$(_agc_command "${tree}")"
    elif [ "${key}" = verify.timeout_seconds ]; then
        printf '==> Way out: give the limit in seconds yourself, then the settings are not read:\n    just verify <id> <seconds>\n'
    elif [[ "${key}" == agents.* ]]; then
        printf '==> Way out: name the CLIs yourself, then the settings are not read:\n    just herdr-start <worker> <reviewer>\n    just herdr-add-worker <worker>\n'
    elif [ -z "${sync}" ] && [ -n "${tree}" ]; then
        printf '==> Way out: sync main and use its copy of the scripts, from the current directory:\n    (cd %s && just sync-main)\n    %s\n' \
            "$(_agc_command "${tree}")" "$(_agc_command bash "${tree}/scripts/${retry[0]}" "${retry[@]:1}")"
    else
        top="$(git rev-parse --show-toplevel)" || return 0
        # shellcheck disable=SC2016 # for the shell it is pasted into
        printf '==> Way out: use a copy of the scripts on %s, from the current directory:\n    copy="$(mktemp -d)" && git -C %s archive %s scripts | tar -x -C "${copy}" && bash "${copy}"/scripts/%s\n' \
            "${ref}" "$(_agc_command "${top}")" "${ref}" "$(_agc_command "${retry[@]}")"
    fi
}

# What every read from main needs.
_agc_ready() {
    _agc_require_jq || return 1
    git rev-parse --git-dir >/dev/null 2>&1 || _agc_error "not inside a git checkout."
}

# agc_get <key>: print the value of a dotted key.
agc_get() {
    local ref config
    [ "$#" -eq 1 ] || { _agc_error "usage: agent-config.sh get <key>"; return 1; }
    _agc_require_jq || return 1
    jq -ne --arg key "$1" "${_AGC_JQ}"' any(rules[]; .path | join(".") == $key)' >/dev/null \
        || { _agc_error "unknown configuration key '$1'."; return 1; }
    _agc_ready || return 1
    ref="$(_agc_main_ref)"
    config="$(_agc_config_at "${ref}")" || { _agc_error "could not read ${ref}:${AGC_FILE}."; return 1; }
    _agc_check "${ref}:${AGC_FILE}" "${config}" || { _agc_way_out "${ref}" "$1" >&2; return 1; }
    _agc_value "${config}" "$1"
}

# agc_sync_tier: print github.tier for the fetch that syncs main, and for nothing else. That fetch also has
# to work when origin/main, fetched by something else, has settings that only its own newer reader knows:
# otherwise nothing gets that reader here. Then the tier of local main counts, unless the refused settings
# still say 0. Every unclear case is an error, so that no token is loaded: a tier that can't be read,
# another version of the format, no local main, or refused settings there as well.
agc_sync_tier() {
    local ref config refused said="" old=refs/heads/main
    _agc_ready || return 1
    ref="$(_agc_main_ref)"
    config="$(_agc_config_at "${ref}")" || { _agc_error "could not read ${ref}:${AGC_FILE}."; return 1; }
    if refused="$(_agc_check "${ref}:${AGC_FILE}" "${config}" 2>&1)"; then
        _agc_value "${config}" github.tier
        return
    fi
    if [ "${ref}" != "${old}" ] && _agc_other_reader "${ref}"; then
        said="$(jq -rs '
            def field($key): if type != "object" then error("unclear") else has($key) end;
            if length != 1 then error("unclear") else .[0] end
            | if field("version") and .version != 1 then error("unclear") # another format can say it elsewhere
              elif field("github") | not then "nothing"
              elif .github | field("tier") | not then "nothing"
              else .github.tier | if . == 0 then "0" elif . == 1 or . == 2 then "more" else error("unclear") end end
            ' <<<"${config}" 2>/dev/null)" || said=""
    fi
    if [ "${said}" = 0 ]; then
        printf '0\n'
        return
    fi
    if [ -n "${said}" ] && git show-ref --verify --quiet "${old}" && config="$(_agc_config_at "${old}")" \
        && _agc_check "${old}:${AGC_FILE}" "${config}"; then
        printf '==> The settings on %s need newer scripts, so github.tier of local main decides about this fetch.\n' "${ref}" >&2
        _agc_value "${config}" github.tier
        return
    fi
    printf '%s\n' "${refused}" >&2
    _agc_way_out "${ref}" github.tier sync >&2
    return 1
}

# agc_validate [<file>]: check the working tree's config, or <file>.
agc_validate() {
    local file label root config agent
    [ "$#" -le 1 ] || { _agc_error "usage: agent-config.sh validate [<file>]"; return 1; }
    _agc_require_jq || return 1
    if [ "$#" -eq 1 ]; then
        file="$1" label="$1"
        [ -e "${file}" ] || { _agc_error "${file}: no such file."; return 1; }
    else
        root="$(git rev-parse --show-toplevel 2>/dev/null)" || { _agc_error "not inside a git checkout."; return 1; }
        file="${root}/${AGC_FILE}" label="${AGC_FILE}"
        if [ ! -e "${file}" ] && [ ! -L "${file}" ]; then
            printf '==> No %s: the built-in defaults apply.\n' "${AGC_FILE}"
            return 0
        fi
        # A commit stores only a symlink's target path, so `get` would fail on it after the merge.
        if [ -L "${file}" ] || [ ! -f "${file}" ]; then
            _agc_error "${label}: must be a regular file."
            return 1
        fi
    fi
    config="$(<"${file}")" || { _agc_error "${label}: could not be read."; return 1; }
    _agc_check "${label}" "${config}" || return 1

    agent="$(jq -r "${_AGC_JQ}"'
        effective_key("agents.worker") as $worker
        | effective_key("agents.reviewer") | select(. == $worker)' <<<"${config}")" || return 1
    [ -z "${agent}" ] || printf 'WARNING: %s: agents.worker and agents.reviewer are both "%s". A different CLI or model gives a more independent review (AGENTS.md §3).\n' \
        "${label}" "${agent}" >&2
    printf '==> %s is valid.\n' "${label}"
}

_agc_main() {
    local command="${1:-}"
    [ "$#" -eq 0 ] || shift
    case "${command}" in
        get) agc_get "$@" ;;
        validate) agc_validate "$@" ;;
        *) _agc_error "usage: agent-config.sh get <key> | validate [<file>]" ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    _agc_main "$@"
fi
