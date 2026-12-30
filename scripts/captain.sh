#!/usr/bin/env bash
# Captain mode of a host assistant (docs/adr/0015-host-assistant-modes.md): the start, the end and the
# state of a run, and the way into the project's dev container. See the usage text below. Every host assistant
# is a Buddy unless a run is active.
#
# It runs on the host with the human's own `gh` login, and only from its own clone of GitHub's main in
# ~/.agenticwork/<owner>/<repo>/main. The container can write to the shared checkout, so nothing from there
# may run with that login. The host may have macOS's bash 3.2 and BSD tools, or be Git Bash on Windows: use
# only bash 3.2, git, gh, docker and POSIX options, and no just or jq. bash 3.2 stops at an empty array with
# `set -u`, so there are no arrays, only "$@".
#
# The run key prevents mix-ups: a second assistant, or a new conversation, can't carry on a run by accident.
# It is not a secret, and no proof that the human asked for the run. Nothing here can check that.
#
# Next to the clone are two files:
#   captain-run        the record of the run, one key=value line per field; see load_run
#   captain-workspace  the workspace path given last. It is separate, because it survives the end of a run.
#
# An update can replace this file while bash still reads it. So everything is in functions, and the last
# command is one group that ends with `exit`: bash has read the whole file before it runs anything.
#
# Exit codes: 0 done, 1 error or refused. exec and herdr pass on the exit code from the container, which can be
# 1 as well. So its own errors start with "ERROR: captain.sh:", and it says so if a code came from docker exec.
# Everything it says itself goes to stderr.
set -euo pipefail

MAX_HOURS=87600 # ten years; far below anything that could overflow
NEWLINE=$'\n'
ROOT="" RUN_DIR="" REPO="" TMP_FILE=""

die() { printf 'ERROR: captain.sh: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*" >&2; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

usage() {
    cat <<'USAGE'
Usage: bash scripts/captain.sh <command>

  start "<scope>" --workspace <path> [--hours <n>] [--replace]
            Start a run and print its key. Only when the human asks for it, for named approved specs.
            --workspace  the project's folder on the host, as an absolute path
            --hours      end the run after <n> hours; without it, the run has no time limit
            --replace    end a run that is still active
  stop --key <run key>
            End the run.
  status    Show the run, whether the project allows one, and the open agent PRs.
  exec [--key <run key>] [--workspace <path>] <recipe> [<args>]
            Run a just recipe in the project's running dev container, in the main checkout.
  herdr [--key <run key>] [--workspace <path>] <args>
            Run the container's herdr.
            --key        needed while a run is active; without a run, leave it out
            --workspace  the project's folder on the host; without it, the one given to the last start
            These options come first: everything from the recipe on belongs to the recipe. Output and exit
            code are those of the command. It gets no stdin.

It runs only on the host, from its own clone of GitHub's main. Create that once:

  git clone https://github.com/<owner>/<repo> ~/.agenticwork/<owner>/<repo>/main
  bash ~/.agenticwork/<owner>/<repo>/main/scripts/captain.sh status
USAGE
}

usage_error() {
    printf 'ERROR: captain.sh: %s\n\n' "$1" >&2
    usage >&2
    exit 1
}

# --- small helpers ---------------------------------------------------------------

# The digits are written out, because a range like 0-9 depends on the locale.
is_digits() { case "$1" in "" | *[!0123456789]*) return 1 ;; esac; }
is_key() {
    case "$1" in *[!0123456789abcdef]*) return 1 ;; esac
    [ "${#1}" -eq 32 ]
}
# A time in seconds since 1970, without the leading zero that would make it octal, and small enough to compute with.
is_time() {
    case "$1" in 0*) return 1 ;; esac
    is_digits "$1" && [ "${#1}" -le 11 ]
}

now() {
    local seconds
    seconds="$(date +%s)" || seconds=""
    is_time "${seconds}" || die "could not read the clock."
    printf '%s\n' "${seconds}"
}

# utc <seconds since 1970>: print the date and time. GNU and BSD date have no common option for this, so it is
# computed: the days are counted from 0000-03-01, in eras of 400 years, which puts a leap day at a year's end.
utc() {
    local days=$(($1 / 86400 + 719468)) seconds=$(($1 % 86400)) era doe yoe doy mp year month
    era=$((days / 146097))
    doe=$((days % 146097))
    yoe=$(((doe - doe / 1460 + doe / 36524 - doe / 146096) / 365))
    doy=$((doe - (365 * yoe + yoe / 4 - yoe / 100)))
    mp=$(((5 * doy + 2) / 153))
    month=$((mp < 10 ? mp + 3 : mp - 9))
    year=$((yoe + era * 400 + (month <= 2 ? 1 : 0)))
    printf '%04d-%02d-%02d %02d:%02d UTC\n' "${year}" "${month}" "$((doy - (153 * mp + 2) / 5 + 1))" \
        "$((seconds / 3600))" "$((seconds % 3600 / 60))"
}

# Git Bash would rewrite arguments that look like paths, and a jq filter can.
github() { MSYS_NO_PATHCONV=1 gh "$@"; }

# The container's paths have to arrive as they are, too. docker never gets this script's stdin: a call inside a
# `while read` loop would take the rest of the loop's input, and one with an open pipe could wait forever. No
# recipe or herdr command that a host assistant needs reads from it: text is passed as an argument.
docker_cli() { MSYS_NO_PATHCONV=1 docker "$@" </dev/null; }

lower() { printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'; }

# --- the clone -------------------------------------------------------------------

# require_clone: set ROOT, RUN_DIR and REPO, or refuse to run from here. The place comes first and without
# git: in a checkout that the container can write to, even `git status` could start a program.
require_clone() {
    local owner name expected part url
    [ -n "${HOME:-}" ] || die "HOME is not set."
    ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)" || die "could not find the folder of this script."
    RUN_DIR="${ROOT%/*}"
    name="${RUN_DIR##*/}"
    owner="${RUN_DIR%/*}"
    owner="${owner##*/}"
    expected="${HOME}/.agenticwork"
    # -ef compares the folders, not their names: Git Bash and macOS have several spellings for one folder.
    [ -n "${owner}" ] && [ "${ROOT}" -ef "${expected}/${owner}/${name}/main" ] || wrong_place
    # A link could lead from there to the shared checkout.
    for part in "" "/${owner}" "/${owner}/${name}" "/${owner}/${name}/main"; do
        [ ! -L "${expected}${part}" ] || wrong_place
    done
    REPO="${owner}/${name}"
    # In a linked worktree .git is a file, and the configuration is that of the other checkout.
    [ -d "${ROOT}/.git" ] && [ ! -L "${ROOT}/.git" ] || die "${ROOT} is not a clone of its own. Create it with:
  git clone https://github.com/${REPO} ~/.agenticwork/${REPO}/main"

    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE
    export GIT_TERMINAL_PROMPT=0 GH_HOST=github.com
    # gh runs git in the current directory, which may be the shared checkout.
    cd -- "${ROOT}" || die "could not change to ${ROOT}."

    # The URL as it is configured. It isn't printed, because it could contain a token.
    url="$(git config --get-all remote.origin.url)" || url=""
    url="${url%/}"
    url="${url%.git}"
    [ "$(lower "${url}")" = "$(lower "https://github.com/${REPO}")" ] \
        || die "the origin of ${ROOT} is not https://github.com/${REPO}. Correct it, or create the clone again."
    [ "$(git symbolic-ref -q HEAD)" = refs/heads/main ] || die "${ROOT} is not on the branch main."
    require_clean
}

wrong_place() {
    die "captain.sh runs only from its own clone of GitHub's main, ~/.agenticwork/<owner>/<repo>/main, and not from ${ROOT}. Create the clone with:
  git clone https://github.com/<owner>/<repo> ~/.agenticwork/<owner>/<repo>/main"
}

# The clone must be exactly a state of GitHub's main. git status doesn't tell about commits.
require_clean() {
    local changes
    changes="$(git status --porcelain --untracked-files=normal --ignore-submodules=none)" || die "git status failed in ${ROOT}."
    [ -z "${changes}" ] || die "${ROOT} has local changes. This clone must stay as it is on GitHub:
${changes}"
    git merge-base --is-ancestor HEAD refs/remotes/origin/main \
        || die "main in ${ROOT} has commits that GitHub's main doesn't have. This clone must stay as it is on GitHub. Move them to a branch, or create the clone again."
}

# update_clone: fast-forward the clone to GitHub's main. If that changes this script, stop: the version that
# runs is outdated then, and the new one has to decide everything.
update_clone() {
    local before after
    before="$(git rev-parse HEAD:scripts/captain.sh)" || die "scripts/captain.sh is not part of main in ${ROOT}."
    git fetch --quiet origin +refs/heads/main:refs/remotes/origin/main || die "could not fetch main of ${REPO} from GitHub."
    require_clean
    git merge --quiet --ff-only refs/remotes/origin/main >&2 || die "could not bring ${ROOT} to GitHub's main."
    after="$(git rev-parse HEAD:scripts/captain.sh)" || die "GitHub's main no longer has scripts/captain.sh."
    [ "${before}" = "${after}" ] || die "the update from GitHub changed captain.sh itself. Nothing else was done: run it again."
}

# --- what the project and GitHub allow -------------------------------------------

# config_value <config> <key> <default>: print the raw JSON value of a key, as scripts/setup-github.sh does. The
# schema has each name only once. The colon belongs to the pattern: a gate path can be called "allowed".
config_value() {
    local found value='("[^"]*"|[^],}"[:space:]]+)'
    found="$(grep -oE "\"$2\"[[:space:]]*:[[:space:]]*${value}?" <<<"$1")" || [ "$?" -eq 1 ] || return 1
    [ -n "${found}" ] || { printf '%s\n' "$3"; return; }
    found="${found#*:}"
    printf '%s\n' "${found#"${found%%[![:space:]]*}"}"
}

# project_problem: print why the settings of the clone's main allow no run; nothing if they do.
project_problem() {
    local config="" allowed gate file=.agenticwork.json
    if git cat-file -e "HEAD:${file}" 2>/dev/null; then
        config="$(git show "HEAD:${file}")" || { echo "${file} could not be read"; return; }
        config="${config//${NEWLINE}/ }" # grep works by line, but JSON may break the line after a key
    fi
    allowed="$(config_value "${config}" allowed false)" || { echo "${file} could not be searched"; return; }
    gate="$(config_value "${config}" merge_gate '"human"')" || { echo "${file} could not be searched"; return; }
    case "${allowed}${gate}" in
        *"${NEWLINE}"*) echo "${file} has captain.allowed or github.merge_gate more than once"; return ;;
    esac
    if [ "${allowed}" != true ]; then
        echo "captain.allowed is ${allowed} in ${file} on main, not true. Only the human changes that, by merging a PR"
    elif [ "${gate}" != '"approval"' ]; then
        gate="${gate#\"}"
        echo "github.merge_gate is ${gate%\"} in ${file} on main, but a Captain needs approval (see: just setup-github)"
    fi
}

# require_permission: the conditions for a run that don't depend on the human's request.
require_permission() {
    local problem found role
    problem="$(project_problem)"
    [ -z "${problem}" ] || die "this project allows no Captain run: ${problem}."
    command -v gh >/dev/null 2>&1 || die "gh not found. Install the GitHub CLI: https://cli.github.com"
    role="$(github repo view "${REPO}" --json viewerPermission --jq '.viewerPermission // "NONE"')" \
        || die "could not read the role of your gh login on ${REPO}."
    [ "${role}" = ADMIN ] || die "your gh login has the role ${role:-NONE} on ${REPO}, but a Captain needs admin rights."
    # One rule must have all three settings, as scripts/agent-github.sh requires before a push.
    found="$(github api --paginate "repos/${REPO}/rules/branches/main" --jq '.[] | select(.type == "pull_request") | .parameters
        | select((.required_approving_review_count | type == "number" and . >= 1)
            and .dismiss_stale_reviews_on_push == true and .require_last_push_approval == true) | "found"')" \
        || die "could not read the branch rules of main on ${REPO}."
    [ -n "${found}" ] || die "no active rule for main on ${REPO} requires an approval that a later push dismisses and that covers the last push. The human applies it with: just setup-github"
}

# --- the record of the run -------------------------------------------------------

# load_run: read the record and set RUN_STATE to
#   none      there is no record
#   damaged   it isn't exactly what write_run writes, so it counts as no run, and no key belongs to it
#   over      its time limit has passed
#   active
# and RUN_KEY, RUN_SCOPE, RUN_STARTED and RUN_ENDS (empty without a limit) for the last two. The record is never
# sourced or evaluated. Each line has its fixed place, and everything after its first equal sign is the value.
# The scope is free text of one line, so it can't add a line. A record that was cut off has no last line.
load_run() {
    local file="${RUN_DIR}/captain-run" line n=0 key="" scope="" started="" ends=""
    RUN_STATE=none RUN_KEY="" RUN_SCOPE="" RUN_STARTED="" RUN_ENDS=""
    [ -e "${file}" ] || [ -L "${file}" ] || return 0
    RUN_STATE=damaged
    [ -f "${file}" ] && [ ! -L "${file}" ] && [ -r "${file}" ] || return 0
    while IFS= read -r line; do
        n=$((n + 1))
        case "${n}:${line}" in
            1:version=1 | 6:complete=yes) ;;
            2:key=*) key="${line#*=}" ;;
            3:scope=*) scope="${line#*=}" ;;
            4:started=*) started="${line#*=}" ;;
            5:ends=*) ends="${line#*=}" ;;
            *) return 0 ;;
        esac
    done < "${file}"
    # What is left in `line` had no line break.
    [ "${n}" -eq 6 ] && [ -z "${line}" ] && is_key "${key}" && is_time "${started}" && [ -z "$(scope_problem "${scope}")" ] || return 0
    if [ -n "${ends}" ]; then
        is_time "${ends}" && [ "${ends}" -gt "${started}" ] || return 0
    fi
    RUN_KEY="${key}" RUN_SCOPE="${scope}" RUN_STARTED="${started}" RUN_ENDS="${ends}"
    line="$(now)" || exit 1
    if [ -n "${ends}" ] && [ "${line}" -ge "${ends}" ]; then RUN_STATE=over; else RUN_STATE=active; fi
}

# run_is_active: whether the run that load_run found is under way.
run_is_active() { [ "${RUN_STATE}" = active ]; }

# key_fits <key>: whether it belongs to the run that load_run found, active or over. Ask run_is_active as well
# before anything that needs an active run.
key_fits() { [ -n "$1" ] && [ -n "${RUN_KEY}" ] && [ "$1" = "${RUN_KEY}" ]; }

# scope_problem <scope>: print what is wrong with it; nothing if it is fine.
scope_problem() {
    case "$1" in
        *[![:space:]]*) ;;
        *) echo "the scope is empty: name the approved specs"; return ;;
    esac
    case "$1" in
        *[[:cntrl:]]*) echo "the scope must be one line without control characters" ;;
    esac
}

# describe_run: the run without its key, for the human and for other assistants.
describe_run() {
    printf 'Scope: %s\n' "${RUN_SCOPE}"
    printf 'Started: %s\n' "$(utc "${RUN_STARTED}")"
    if [ -n "${RUN_ENDS}" ]; then
        printf 'Ends: %s\n' "$(utc "${RUN_ENDS}")"
    else
        printf 'Ends: no time limit\n'
    fi
}

# write_private <name> <text>: create or replace a file next to the clone in one step. Only the user can read
# it, from its creation on: mktemp and the umask see to that, and nothing is changed afterwards. Git Bash on
# Windows may not enforce this mode; there the permissions of the home folder decide.
write_private() {
    local file="${RUN_DIR}/$1"
    # mv would put the new file into the folder.
    [ ! -d "${file}" ] || die "${file} is a folder. Remove it."
    umask 077
    TMP_FILE="$(mktemp "${RUN_DIR}/.$1.XXXXXX")" || die "could not write to ${RUN_DIR}."
    if ! printf '%s\n' "$2" > "${TMP_FILE}" || ! mv -f "${TMP_FILE}" "${file}"; then
        die "could not write ${file}."
    fi
    TMP_FILE=""
}

new_key() {
    local key
    key="$(od -An -N16 -tx1 /dev/urandom | tr -d '[:space:]')" || key=""
    is_key "${key}" || die "could not create a run key."
    printf '%s\n' "${key}"
}

# --- the dev container -----------------------------------------------------------

# is_workspace <path>: whether it is an absolute path of one line.
is_workspace() {
    case "$1" in
        *[[:cntrl:]]*) return 1 ;;
        /* | [A-Za-z]:[\\/]* | \\\\*) ;; # POSIX, a Windows drive, a Windows network path
        *) return 1 ;;
    esac
}

# plain_path <path>: print one spelling for all of a folder's: /e/dev/x, E:/dev/x and e:\dev\x\ are the same.
# Two folders that differ only in case look the same as well. If both have a container, that is two matches.
plain_path() {
    local path
    path="$(printf '%s\n' "$1" | tr "\\\\" / | tr '[:upper:]' '[:lower:]')"
    case "${path}" in [a-z]:/*) path="/${path%%:*}${path#*:}" ;; esac
    while [ "${#path}" -gt 1 ] && [ "${path%/}" != "${path}" ]; do path="${path%/}"; done
    printf '%s\n' "${path}"
}

# find_container <workspace>: set CONTAINER to the ID of the one running dev container of this folder, and
# CONTAINER_NAME. Names and labels of other containers are only compared and shown. Each container is asked for
# on its own, with the label at the end, so a label with line breaks can't pass for another container. The dot
# after it keeps an empty label, and line breaks at its end, which $(...) would remove.
find_container() {
    local wanted ids id facts state name label line all="" matches="" running=0
    CONTAINER="" CONTAINER_NAME=""
    command -v docker >/dev/null 2>&1 || die "docker not found."
    wanted="$(plain_path "$1")"
    ids="$(docker_cli ps --all --quiet --no-trunc --filter label=devcontainer.local_folder)" \
        || die "could not list the containers. Is Docker running?"
    while IFS= read -r id; do
        [ -n "${id}" ] || continue
        facts="$(docker_cli container inspect --format \
            '{{println .State.Status}}{{println .Name}}{{index .Config.Labels "devcontainer.local_folder"}}.' "${id}")" \
            || die "could not read the state of container ${id}. If it was just removed, run this again."
        facts="${facts%.}"
        state="${facts%%"${NEWLINE}"*}"
        facts="${facts#*"${NEWLINE}"}"
        name="${facts%%"${NEWLINE}"*}"
        name="${name#/}"
        label="${facts#*"${NEWLINE}"}"
        line="${NEWLINE}  ${name} (${state}): ${label//[[:cntrl:]]/?}"
        all="${all}${line}"
        is_workspace "${label}" && [ "$(plain_path "${label}")" = "${wanted}" ] || continue
        # docker exec needs this state: a paused container isn't enough.
        if [ "${state}" = running ]; then
            running=$((running + 1))
            matches="${matches}${line}"
            CONTAINER="${id}" CONTAINER_NAME="${name}"
        fi
    done <<<"${ids}"
    [ "${running}" -ne 0 ] || die "no running dev container for $1. Start it, or name the project's folder with --workspace. The dev containers on this host:${all:- none}"
    [ "${running}" -eq 1 ] || die "more than one running dev container for $1. Stop all but one:${matches}"
}

# find_checkout <workspace>: set CHECKOUT to the folder where CONTAINER mounts the workspace. Other mounts can be
# above it, so only the folder's own one counts. Its source can be spelled like the folder, or be the path in the
# virtual machine of Docker Desktop: /run/desktop/mnt/host/e/dev/x (WSL 2) or /host_mnt/e/dev/x.
find_checkout() {
    local wanted mounts type source destination
    CHECKOUT=""
    wanted="$(plain_path "$1")"
    mounts="$(docker_cli container inspect --format \
        '{{range .Mounts}}{{println .Type}}{{println .Source}}{{println .Destination}}{{end}}' "${CONTAINER}")" \
        || die "could not read the mounts of ${CONTAINER_NAME}."
    while IFS= read -r type && IFS= read -r source && IFS= read -r destination; do
        [ "${type}" = bind ] || continue
        source="$(plain_path "${source}")"
        case "${wanted}" in
            "${source}" | "${source#/run/desktop/mnt/host}" | "${source#/host_mnt}") ;;
            *) continue ;;
        esac
        [ -z "${CHECKOUT}" ] || die "the container ${CONTAINER_NAME} mounts $1 more than once: at ${CHECKOUT} and ${destination}."
        CHECKOUT="${destination}"
    done <<<"${mounts}"
    [ -n "${CHECKOUT}" ] || die "the container ${CONTAINER_NAME} doesn't mount $1 itself, so its folder in there is unknown."
}

# kept_workspace: print the path that start kept; nothing unless the file is exactly what write_private writes.
kept_workspace() {
    local file="${RUN_DIR}/captain-workspace" path="" more=""
    [ -f "${file}" ] && [ ! -L "${file}" ] && [ -r "${file}" ] || return 0
    { IFS= read -r path || path=""; IFS= read -r more && path="" || true; } < "${file}"
    [ -n "${more}" ] || ! is_workspace "${path}" || printf '%s\n' "${path}"
}

# require_key <command> <key> <text sent to the container>...: whether the caller may use the container now. An
# active run needs its key, so that a replaced Captain can't go on dispatching. A key without an active run belongs
# to a Captain who doesn't know that the run is over. A Buddy has no key, and needs none while there is no run.
require_key() {
    local command="$1" key="$2" text
    shift 2
    load_run
    if run_is_active; then
        [ -n "${key}" ] || die "a Captain run is active, so ${command} needs its key: --key <run key>, before the recipe or command."
        key_fits "${key}" || die "this key doesn't belong to the active run. If it was yours, another run has replaced it: you are a Buddy now."
        for text; do
            case "${text}" in *"${RUN_KEY}"*) die "the arguments contain the key of the run. It must not get into the container." ;; esac
        done
    elif [ -n "${key}" ]; then
        case "${RUN_STATE}" in
            over) die "there is no active run: its time limit has passed. You are a Buddy now." ;;
            damaged) die "there is no active run: its record is damaged. You are a Buddy now." ;;
            *) die "there is no active run that this key could belong to. You are a Buddy now." ;;
        esac
    fi
}

# --- commands --------------------------------------------------------------------

start_command() {
    local scope="" workspace="" hours="" replace=0 scopes=0 problem key started ends=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --workspace | --hours)
                [ "$#" -ge 2 ] || usage_error "$1 needs a value."
                if [ "$1" = --hours ]; then
                    hours="$(whole_hours "$2")" || exit 1
                else
                    workspace="$2"
                fi
                shift 2
                ;;
            --replace) replace=1; shift ;;
            -*) usage_error "unknown option: $1" ;;
            *) scope="$1"; scopes=$((scopes + 1)); shift ;;
        esac
    done
    [ "${scopes}" -le 1 ] || usage_error "start takes one scope: put it in quotes."
    problem="$(scope_problem "${scope}")"
    [ -z "${problem}" ] || usage_error "${problem}."
    is_workspace "${workspace}" || usage_error "--workspace needs the absolute path of the project's folder on the host."

    require_clone
    update_clone
    load_run
    if run_is_active && [ "${replace}" -eq 0 ]; then
        die "a run is active already. Only the human can ask to replace it (--replace).
$(describe_run)"
    fi
    require_permission

    key="$(new_key)" || exit 1
    started="$(now)" || exit 1
    [ -z "${hours}" ] || ends=$((started + hours * 3600))
    # Two starts at the same moment both get here. The later one wins, and the other key is refused from then on.
    write_private captain-workspace "${workspace}"
    write_private captain-run "version=1
key=${key}
scope=${scope}
started=${started}
ends=${ends}
complete=yes"
    case "${RUN_STATE}" in
        active) info "Ended the previous run: ${RUN_SCOPE}" ;;
        damaged) warn "replaced a damaged record of an earlier run." ;;
    esac
    load_run
    if ! run_is_active || ! key_fits "${key}"; then
        die "the new record is not there. Another start may have replaced it: see status."
    fi
    info "Captain run started for ${REPO}. Its key is on the next line; stop needs it."
    describe_run >&2
    printf '%s\n' "${key}"
}

# whole_hours <text>: print it as a decimal number. Leading zeros would make it octal in arithmetic, and the
# length is checked before any arithmetic.
whole_hours() {
    local hours="$1"
    is_digits "${hours}" || die "--hours needs a whole number from 1, not '${hours}'."
    hours="${hours#"${hours%%[!0]*}"}"
    [ -n "${hours}" ] || die "--hours needs a whole number from 1."
    [ "${#hours}" -le "${#MAX_HOURS}" ] && [ "${hours}" -le "${MAX_HOURS}" ] \
        || die "--hours can be ${MAX_HOURS} at most. Leave it out for a run without a time limit."
    printf '%s\n' "${hours}"
}

stop_command() {
    local key="" state
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --key)
                [ "$#" -ge 2 ] || usage_error "--key needs a value."
                key="$2"
                shift 2
                ;;
            *) usage_error "unknown argument: $1" ;;
        esac
    done
    [ -n "${key}" ] || usage_error "stop needs --key <run key>."
    require_clone
    load_run
    case "${RUN_STATE}" in
        none) die "there is no active run." ;;
        damaged) die "there is no active run: its record is damaged. The next start replaces it." ;;
    esac
    key_fits "${key}" || die "this key doesn't belong to the current run. If it was yours, another run has replaced it: you are a Buddy now."
    state="${RUN_STATE}"
    rm -f "${RUN_DIR}/captain-run" || die "could not remove ${RUN_DIR}/captain-run."
    if [ "${state}" = over ]; then
        info "The run was already over: its time limit had passed. Its record is removed."
    else
        info "The run is stopped: ${RUN_SCOPE}"
    fi
}

status_command() {
    local problem prs
    [ "$#" -eq 0 ] || usage_error "status takes no arguments."
    require_clone
    load_run
    echo "Repository: ${REPO}"
    case "${RUN_STATE}" in
        active) echo "Mode: Captain"; describe_run ;;
        none) echo "Mode: Buddy (no run)" ;;
        over) echo "Mode: Buddy (the last run is over: its time limit has passed)"; describe_run ;;
        damaged) echo "Mode: Buddy (the record of the last run is damaged, so it doesn't count)" ;;
    esac
    # Only start updates the clone and looks at GitHub's rules.
    problem="$(project_problem)"
    echo "Allowed by the project: ${problem:+no, }${problem:-yes} (main at $(git rev-parse --short HEAD), as last updated)"
    # The branches a Captain may merge. Titles are left out: they are text from the container.
    if prs="$(github pr list -R "${REPO}" --state open --limit 1000 --json number,headRefName,isDraft,isCrossRepository --jq '.[]
        | select((.isCrossRepository | not) and (.headRefName | test("^(task|plan|fix)/")))
        | "  #\(.number) \(.headRefName) (\(if .isDraft then "draft" else "ready" end))"')"; then
        echo "Open agent PRs:${prs:+${NEWLINE}}${prs:- none}"
    else
        echo "Open agent PRs: unknown"
        die "could not list the open PRs of ${REPO}."
    fi
}

# container_command <exec|herdr> [<option>...] <argument>...: run just or herdr in the container.
container_command() {
    local command="$1" program=herdr key="" workspace="" code=0
    shift
    [ "${command}" = herdr ] || program=just
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --key | --workspace)
                [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error "$1 needs a value."
                if [ "$1" = --key ]; then key="$2"; else workspace="$2"; fi
                shift 2
                ;;
            -*) usage_error "unknown option: ${1%%=*}" ;; # what follows could be the key
            *) break ;;
        esac
    done
    [ -n "${1:-}" ] || usage_error "${command} needs something to run."
    [ -z "${workspace}" ] || is_workspace "${workspace}" || usage_error "--workspace needs an absolute path on the host."

    require_clone
    require_key "${command}" "${key}" "$@"
    if [ -z "${workspace}" ]; then
        workspace="$(kept_workspace)"
        [ -n "${workspace}" ] || die "no usable path is kept from an earlier start. Name the project's folder on the host with --workspace."
    fi
    find_container "${workspace}"
    find_checkout "${workspace}"
    # No -t: a terminal would put carriage returns into the output. No -i: see docker_cli. No login shell is needed
    # to find just and herdr, and no shell at all means that nothing expands the arguments.
    docker_cli exec -w "${CHECKOUT}" "${CONTAINER}" "${program}" "$@" || code=$?
    [ "${code}" -eq 0 ] || info "docker exec returned ${code} for '${program} $1' in ${CONTAINER_NAME}. This is not an error of captain.sh."
    exit "${code}"
}

main() {
    [ "${AGENTIC_WORK_CONTAINER:-}" != 1 ] || die "captain.sh never runs in the container: a Captain works on the host, with the human's own gh login."
    trap '[ -z "${TMP_FILE}" ] || rm -f "${TMP_FILE}"' EXIT
    [ "$#" -gt 0 ] || usage_error "no command given."
    local command="$1"
    shift
    case "${command}" in
        start) start_command "$@" ;;
        stop) stop_command "$@" ;;
        status) status_command "$@" ;;
        exec | herdr) container_command "${command}" "$@" ;;
        help | -h | --help) usage ;;
        *) usage_error "unknown command: ${command}" ;;
    esac
}

{ main "$@"; exit; }
