#!/usr/bin/env bash
# Captain mode of a host assistant (docs/adr/0015-host-assistant-modes.md): the start, the end and the
# state of a run, the way into the project's dev container, and the only way a Captain merges. See the usage text
# below. Every host assistant is a Buddy unless a run is active.
#
# It runs on the host with the human's own `gh` login, and only from its own clone of GitHub's main, in the place that
# the human chose and `register` noted. The container can write to the shared checkout, so nothing from there
# may run with that login. The host may have macOS's bash 3.2 and BSD tools, or be Git Bash on Windows: use
# only bash 3.2, git, gh, docker and POSIX options, and no just or jq. bash 3.2 stops at an empty array with
# `set -u`, so there are no arrays, only "$@".
#
# The run key prevents mix-ups: a second assistant, or a new conversation, can't carry on a run by accident.
# It is not a secret, and no proof that the human asked for the run. Nothing here can check that.
#
# The state folder ~/.agenticwork/<owner>/<repo>, in lower case, has three files, wherever the clone is:
#   captain-clone      the full path of the clone, noted by register. Without it, nothing else runs.
#   captain-run        the record of the run, one key=value line per field; see load_run
#   captain-workspace  the workspace path given last. It is separate, because it survives the end of a run.
# and captain-lock, a folder that exists only while register or start writes them.
#
# An update can replace this file while bash still reads it. So everything is in functions, and the last
# command is one group that ends with `exit`: bash has read the whole file before it runs anything.
#
# Exit codes: 0 done, 1 error or refused, 2 a condition of check-pr or merge doesn't hold, or GitHub refused the merge
# and nothing is left behind. 129, 130 and 143: merge was interrupted. exec and herdr pass on the exit
# code from the container, which can be 1 or 2 as well. So its own errors start with "ERROR: captain.sh:", and it
# says so if a code came from docker exec.
# Everything it says itself goes to stderr.
set -euo pipefail

MAX_HOURS=87600 # ten years; far below anything that could overflow
NEWLINE=$'\n'
DOCKER_SECONDS=30 # how long docker may take for an answer about the containers
ROOT="" RUN_DIR="" REPO="" NOTED="" TMP_FILE="" LOCK=""
PR="" # the number of the pull request, only for check-pr and merge

# What a Captain may not merge (spec 0004 §4.5), together with AGENT_FILES: its own limits, the guards, the container's
# setup and GitHub's side. The human merges every PR that touches one. An entry stands for the file or folder at this
# place itself and for everything in it.
PROTECTED_PATHS=".agenticwork.json
.devcontainer
.devcontainer.json
.github/rulesets
.github/workflows
base-image/guards
scripts/captain.sh
scripts/render-guards.sh
scripts/setup-github.sh"

# GATE_PATHS, AGENT_FILES and matching_files are the same as in scripts/agent-pr.sh; tests/captain.bats compares them,
# and checks that every protected file is a gate change. The project adds its own with pr.gate_paths.
GATE_PATHS="justfile
template.just
scripts
tests
.github
.githooks
.agenticwork.json
.devcontainer
.devcontainer.json
base-image/guards"

# Rules and settings that a CLI loads, as names of files and folders. They count in every folder, because CLIs also load
# them from subfolders. All are gate changes, and protected, except for the project's own skills: see matching_files.
AGENT_FILES="AGENTS.md
AGENTS.override.md
CLAUDE.md
CLAUDE.local.md
GEMINI.md
.claude
.codex
.gemini
.mcp.json
.agents
.agent
_agents
_agent"

die() { printf 'ERROR: captain.sh: %s\n' "$*" >&2; exit 1; }
# refuse <condition> <text>: a condition doesn't hold. For check-pr and merge that is an answer, with an exit code of its own.
refuse() {
    [ -n "${PR}" ] || die "$2"
    printf 'ERROR: captain.sh: PR #%s may not be merged (%s): %s\n' "${PR}" "$1" "$2" >&2
    exit 2
}
info() { printf '==> %s\n' "$*" >&2; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

usage() {
    cat <<'USAGE'
Usage: bash scripts/captain.sh <command>

  register --workspace <path>
            Note the clone that this script is in as the Captain's. It replaces the clone noted before, but deletes
            nothing. Refused while a run is active.
            --workspace  the project's folder on the host, as an absolute path
  start "<scope>" --workspace <path> [--hours <n>] [--replace]
            Start a run and print its key. Only when the human asks for it, for the specs, tasks or other work they name.
            --workspace  the project's folder on the host, as an absolute path
            --hours      end the run after <n> hours; without it, the run has no time limit
            --replace    end a run that is still active
  stop --key <run key>
            End the run.
  status    Show the run, the place of the clone, whether the project allows one, and the open agent PRs.
  exec [--key <run key>] [--workspace <path>] <recipe> [<args>]
            Run a just recipe in the project's running dev container, in the main checkout.
  herdr [--key <run key>] [--workspace <path>] <args>
            Run the container's herdr.
            --key        needed while a run is active; without a run, leave it out
            --workspace  the project's folder on the host; without it, the one given last to register or start
            These options come first: everything from the recipe on belongs to the recipe. Output and exit
            code are those of the command. It gets no stdin.
  check-pr <pr> <sha> --key <run key> [--reviewer <name>] [--repairs-main]
            Check every condition for merging the reviewed commit, and change nothing on GitHub. Exit code 0:
            it may be merged; 2: a condition doesn't hold; 1: an error, or an answer that can't be read.
            <sha>           the full commit that was reviewed
            --reviewer      who else reviewed exactly this commit. Needed for plan/* and fix/* branches, for a PR
                            by your own account, and for a task that was completed before
            --repairs-main  the PR repairs main, so failed checks of main don't count
  merge <pr> <sha> --key <run key> [--reviewer <name>] [--repairs-main] --review "<text>"
            Check the same conditions, leave a review and merge exactly this commit. A PR by your own account gets a
            comment and is merged with the admin bypass, because GitHub accepts no approval by the author. Every
            other PR gets an approval, which is withdrawn if the merge fails.
            --review        what you checked and found. It is published on the PR as it is
            Exit code 0: merged; 2: not merged, and no approval is left; 1: an error, so read what it says.

It runs only on the host, from its own clone of GitHub's main. The human chooses where that is. No container may mount
the folder, and it must not be the project's folder, in it or around it. Create and register the clone once:

  git clone https://github.com/<owner>/<repo> ~/.agenticwork/<owner>/<repo>/main
  bash ~/.agenticwork/<owner>/<repo>/main/scripts/captain.sh register --workspace <path>

To move it, do the same with another folder. ~/.agenticwork/<owner>/<repo> itself keeps the state, wherever the clone is.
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
# A full commit ID as git and GitHub write it.
is_sha() {
    case "$1" in *[!0123456789abcdef]*) return 1 ;; esac
    [ "${#1}" -eq 40 ]
}
is_boolean() { [ "$1" = true ] || [ "$1" = false ]; }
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

# without_hints: drop gh's hints to coding agents from stdin: a line that starts with "hint:", and the indented lines
# after it. Every other line stays.
without_hints() { awk '/^hint:/ { hint = 1; next } hint && /^[ \t]/ { next } { hint = 0; print }'; }

# github <argument>...: run gh. Its stdout and stdin are the caller's. Its stderr counts only if it fails: then the
# reason goes to stderr without the hints, which gh also writes after a success. So never read an answer with 2>&1.
# Git Bash would rewrite arguments that look like paths, and a jq filter can.
github() {
    local says reason code=0
    { says="$(MSYS_NO_PATHCONV=1 gh "$@" 2>&1 1>&3 3>&-)" || code=$?; } 3>&1
    if [ "${code}" -ne 0 ] && [ -n "${says}" ]; then
        reason="$(without_hints <<<"${says}")" || reason=""
        printf '%s\n' "${reason:-${says}}" >&2 # a hint is better than no reason at all
    fi
    return "${code}"
}

# docker_cli <argument>...: run docker without a time limit, for a command in the container. Questions go through
# ask_docker. The container's paths have to arrive as they are, too. docker never gets this script's stdin: with an open
# pipe it could wait forever. No recipe or herdr command that a host assistant needs reads from it: text is passed as an
# argument.
docker_cli() { MSYS_NO_PATHCONV=1 docker "$@" </dev/null; }

lower() { printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'; }

# --- the clone -------------------------------------------------------------------

# In a checkout that the container can write to, even `git status` or `git config` can start a program that its
# configuration names (ADR-0008). So there is no git at all before the place is known to be out of its reach:
#   find_clone           only reads files, and tells which project this is
#   require_note         the human has registered this place; or
#   require_place        the place is allowed, for register and start
#   require_own_objects  the clone's objects are nowhere else, for register and start
#   enter_clone          from here on git may run

# require_clone: what every command but register and start needs.
require_clone() {
    find_clone
    require_note
    enter_clone
}

# place_error <text>: refuse this place, and say how to get a clone that works.
place_error() {
    local repo="${REPO:-<owner>/<repo>}"
    die "$1
The human chooses where the Captain's clone is. To create one, in a folder that no container mounts:
  git clone https://github.com/${repo} ~/.agenticwork/${repo}/main
To have captain.sh run from a clone, call its own script once:
  bash <clone>/scripts/captain.sh register --workspace <the project's folder on the host>"
}

# find_clone: set ROOT, REPO and RUN_DIR, the state folder. It only reads.
find_clone() {
    local home part
    [ -n "${HOME:-}" ] || die "HOME is not set."
    home="$(real_dir "${HOME}")" || die "could not find the home folder ${HOME}."
    ROOT="$(real_dir "$(dirname -- "${BASH_SOURCE[0]}")/..")" || die "could not find the folder of this script."
    is_workspace "${ROOT}" || die "the path of this script's folder can't be noted: it has a control character."
    # In a linked worktree .git is a file, and the configuration is that of the other checkout.
    [ -d "${ROOT}/.git" ] && [ ! -L "${ROOT}/.git" ] || place_error "${ROOT} is not a clone of its own."
    # The URL isn't printed, because it could contain a token.
    REPO="$(repo_of "$(origin_url)")"
    [ -n "${REPO}" ] || place_error "the origin of ${ROOT} is not a plain https://github.com/<owner>/<repo>. Another host, SSH and a login in the URL are not accepted. Correct it, or create the clone again."
    RUN_DIR="${home%/}/.agenticwork/${REPO}"
    # A link could lead from there into the shared checkout.
    for part in "${RUN_DIR%/*/*}" "${RUN_DIR%/*}" "${RUN_DIR}"; do
        [ ! -L "${part}" ] || die "${part} is a link, but the state of the runs has to be in a real folder there. Remove the link."
    done
}

# real_dir <path>: print the full path of a folder, without links.
real_dir() { (CDPATH='' cd -P -- "$1" 2>/dev/null && pwd -P); }

# origin_url: print each URL of the remote origin that .git/config itself has, without includes. This reads only the
# usual way to write it; enter_clone compares the result with what git reads.
origin_url() {
    local file="${ROOT}/.git/config"
    [ -f "${file}" ] && [ ! -L "${file}" ] && [ -r "${file}" ] || return 0
    LC_ALL=C awk '
        { sub(/\r$/, "") }
        /^[ \t]*\[/ {
            inside = match($0, /^[ \t]*\[[Rr][Ee][Mm][Oo][Tt][Ee][ \t]+"origin"\]/)
            $0 = substr($0, RSTART + RLENGTH)
        }
        inside && sub(/^[ \t]*[Uu][Rr][Ll][ \t]*=[ \t]*/, "") { sub(/[ \t]+$/, ""); print }' "${file}"
}

# repo_of <URL>: print "<owner>/<repo>" in lower case, because GitHub ignores case. Nothing if it isn't a plain https URL
# of a repository on GitHub.
repo_of() {
    local url repo owner name
    url="$(LC_ALL=C lower "$1")"
    url="${url%/}"
    url="${url%.git}"
    repo="${url#https://github.com/}"
    owner="${repo%%/*}"
    name="${repo#*/}"
    [ "${url}" = "https://github.com/${owner}/${name}" ] || return 0
    case "${owner}" in "" | *[!abcdefghijklmnopqrstuvwxyz0123456789_-]*) return 0 ;; esac
    case "${name}" in "" | . | .. | *[!abcdefghijklmnopqrstuvwxyz0123456789._-]*) return 0 ;; esac
    printf '%s\n' "${repo}"
}

# is_noted: whether the note names this clone; sets NOTED to what it names. The path has to lead there without a link,
# as register wrote it: a link in the noted place could lead to the shared checkout.
is_noted() {
    NOTED="$(kept_path captain-clone)"
    [ -n "${NOTED}" ] && [ "${NOTED}" -ef "${ROOT}" ] && [ "$(real_dir "${NOTED}")" = "${NOTED}" ]
}

require_note() {
    local file="${RUN_DIR}/captain-clone" reason
    ! is_noted || return 0
    if [ -n "${NOTED}" ]; then
        reason="the noted clone is ${NOTED}"
        [ -d "${NOTED}" ] || reason="${reason}, which is gone"
    elif [ -e "${file}" ] || [ -L "${file}" ]; then
        reason="the note ${file} is damaged"
    else
        reason="no clone is noted yet"
    fi
    place_error "captain.sh runs only from the clone that is noted for the repository of its origin, ${REPO}, and not from ${ROOT}: ${reason}."
}

# enter_clone: go there, and check with git that it is a clone of GitHub's main without anything of its own.
enter_clone() {
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE
    export GIT_TERMINAL_PROMPT=0 GH_HOST=github.com
    # gh runs git in the current directory, which may be the shared checkout.
    cd -- "${ROOT}" || die "could not change to ${ROOT}."
    # git also reads includes and the user's own configuration.
    [ "$(repo_of "$(git config --get-all remote.origin.url)")" = "${REPO}" ] \
        || die "git reads another origin for ${ROOT} than https://github.com/${REPO}, which is in its .git/config. Correct it, or create the clone again."
    [ "$(git symbolic-ref -q HEAD)" = refs/heads/main ] || die "${ROOT} is not on the branch main."
    require_clean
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

# --- allowed places ----------------------------------------------------------------

# require_place <workspace>: neither the clone nor the state folder may be where a container can write: not the
# project's folder and no folder that a container mounts, nor in one or around one.
require_place() {
    local found place owner folder
    # In a subfolder of the state folder the clone is fine.
    ! is_in "${RUN_DIR}" "${ROOT}" || place_error "the clone can't be in ${ROOT}: that is the state folder ${RUN_DIR}, or a folder around it."
    # First without docker, which may not run.
    MOUNTED=""
    for owner in project docker; do
        [ "${owner}" = project ] || find_mounts
        found="$(overlapping "${ROOT}" "${RUN_DIR}" <<<"the project's folder	$1${MOUNTED}")" \
            || die "could not compare the folders, so no place counts as allowed."
        [ -z "${found}" ] || break
    done
    [ -n "${found}" ] || return 0
    IFS='	' read -r place owner folder <<<"${found}"
    if [ "${place}" = "${ROOT}" ]; then place="the clone can't be in ${ROOT}"; else place="the state folder can't be in ${RUN_DIR}"; fi
    place_error "${place}, because a container could write to it. This folder is the same one, or is in it or around it: ${folder} (${owner}). Upper and lower case make no difference."
}

# require_own_objects: the clone may not use files that are also somewhere else, where a container may write to them. Git
# takes objects from another repository through alternates (git clone --shared or --reference) and commondir. A clone from
# a local folder has hard links: the same files under a second name. This only reads the file system: git itself would
# already use those objects. Nothing tells whether a container can reach the other place, so there is no exception.
require_own_objects() {
    local git="${ROOT}/.git" found reason=""
    local objects="${git}/objects"
    if [ -e "${git}/commondir" ] || [ -L "${git}/commondir" ]; then
        reason="${git}/commondir leads git to another folder"
    elif [ -L "${objects}" ] || [ ! -d "${objects}" ]; then
        reason="${objects} is not a real folder"
    elif [ -e "${objects}/info/alternates" ] || [ -L "${objects}/info/alternates" ]; then
        reason="${objects}/info/alternates can lead git to the objects of another repository"
    elif ! found="$(find "${objects}" \( -type l -o -type f -links +1 \) -print)"; then
        reason="${objects} could not be searched completely"
    elif [ -n "${found}" ]; then
        found="${found%%"${NEWLINE}"*}" # the first one is enough
        if [ -L "${found}" ]; then reason="is a symbolic link"; else reason="has more than one hard link"; fi
        reason="${found//[[:cntrl:]]/?} ${reason}"
    fi
    [ -z "${reason}" ] || place_error "the clone in ${ROOT} must have its own Git objects, which nothing outside it can change, but ${reason}. Clone again from https://github.com/${REPO}, without --shared and --reference, and not from a local folder. Nothing was changed or deleted here."
}

# overlapping <place>...: stdin has lines "<owner><tab><folder>". Print "<place><tab><owner><tab><folder>" for the first folder
# that is one of the places, or in it or around it. The places are full paths without links; they need not exist.
# The names are compared, because docker can name a folder in a way that doesn't work on this host. And the folders
# themselves are compared (-ef), because of links and of everything else that gives one folder two names.
overlapping() {
    local lines places="" owner folder path small real place lowered
    lines="$(spellings)" && [ -n "${lines}" ] || return 1
    for place; do
        lowered="$(LC_ALL=C lower "${place}")" || return 1
        places="${places}${place}	${lowered}${NEWLINE}"
    done
    while IFS='	' read -r owner folder path small; do
        real="$(real_path "${path}")" || return 1
        if [ "${real}" = "${path}" ]; then real="${small}	${real}"; else real="$(LC_ALL=C lower "${real}")	${real}" || return 1; fi
        while IFS='	' read -r place lowered; do
            [ -n "${place}" ] || continue
            if is_below "${small}" "${lowered}" || is_below "${lowered}" "${small}" \
                || is_below "${real%%	*}" "${lowered}" || is_below "${lowered}" "${real%%	*}" \
                || is_in "${place}" "${path}" || is_in "${real#*	}" "${place}"; then
                printf '%s\t%s\t%s\n' "${place}" "${owner}" "${folder}"
                return 0
            fi
        done <<<"${places}"
    done <<<"${lines}"
}

# real_path <full path>: print it without links, also if it is a file or doesn't exist: then its nearest folder is
# resolved, and the rest is added. A link to a file, or to nothing, is followed. Returns 1 if that can't be done.
real_path() {
    local dir="$1" rest="" real="" target links=0
    while [ -n "${dir}" ]; do
        if [ -d "${dir}" ]; then
            # Without the right to enter it, the folder above it has to do.
            ! real="$(real_dir "${dir}")" || break
        elif [ -L "${dir}" ]; then
            links=$((links + 1))
            [ "${links}" -le 40 ] && target="$(readlink "${dir}")" && [ -n "${target}" ] || return 1
            case "${target}" in /*) dir="${target}" ;; *) dir="${dir%/*}/${target}" ;; esac
            continue
        fi
        rest="/${dir##*/}${rest}"
        dir="${dir%/*}"
    done
    real="${real%/}${rest}"
    printf '%s\n' "${real:-/}"
}

# is_below <path> <folder>: whether the path is the folder or in it, by name only.
is_below() { case "${1%/}/" in "${2%/}/"*) return 0 ;; *) return 1 ;; esac; }

# is_in <full path without links> <folder>: whether the path is the folder or in it, whatever the folder is called.
is_in() {
    local path="$1"
    while [ -n "${path}" ]; do
        if [ "${path}" = "$2" ] || [ "${path}" -ef "$2" ]; then return 0; fi
        path="${path%/*}"
    done
    [ / -ef "$2" ]
}

# spellings: stdin has lines "<owner><tab><folder>". Print each once for every path that the folder can have on this
# host, "<owner><tab><folder><tab><path><tab><path in lower case>":
#   E:\dev\x is /e/dev/x in Git Bash and /mnt/e/dev/x in WSL
#   /run/desktop/mnt/host/e/dev/x and /host_mnt/e/dev/x are that folder in the virtual machine of Docker Desktop. A
#   folder above those has all of the host's folders in it.
spellings() {
    LC_ALL=C awk -F '\t' '
        function out(path) {
            if (path == "") path = "/"
            if (!((path) in seen)) print $1 "\t" $2 "\t" path "\t" tolower(path)
            seen[path] = 1
        }
        # The path without . and .. in it. That is wrong behind a link, so the path itself counts as well.
        function plain(path,    part, n, i, top, stack, text) {
            n = split(path, part, "/")
            top = 0
            for (i = 1; i <= n; i++) {
                if (part[i] == "" || part[i] == ".") continue
                if (part[i] == "..") { if (top > 0) top-- } else stack[++top] = part[i]
            }
            text = path ~ /^\/\/[^\/]/ ? "/" : "" # a network path
            for (i = 1; i <= top; i++) text = text "/" stack[i]
            return text
        }
        function drives(path,    letter) {
            out(path)
            if (path !~ /^(\/mnt)?\/[A-Za-z](\/|$)/) return
            sub(/^\/mnt/, "", path)
            letter = "/" tolower(substr(path, 2, 1))
            out(letter substr(path, 3))
            out("/mnt" letter substr(path, 3))
        }
        function host(path) {
            drives(path)
            if (path ~ /^\/run(\/desktop(\/mnt)?)?$/) out("/")
            if (sub(/^\/(run\/desktop\/mnt\/host|host_mnt)(\/|$)/, "/", path)) drives(path)
        }
        # Two slashes in front are a network path on Windows, and elsewhere the same as one.
        function each(path) {
            host(path)
            if (path ~ /^\/\//) { sub(/^\/+/, "/", path); host(path) }
        }
        {
            path = $2
            gsub(/\\/, "/", path)
            if (path ~ /^\/\/[?.]\/[A-Za-z]:/) path = substr(path, 5)
            if (path ~ /^[A-Za-z]:/) path = "/" substr(path, 1, 1) substr(path, 3)
            sub(/^\/\/[Ww][Ss][Ll]\$\//, "//wsl.localhost/", path)
            if (path ~ /\/\.\.(\/|$)/) each(path)
            each(plain(path))
        }'
}

# ask_docker <argument>...: set ANSWER to what docker prints. Returns 1 if it fails, takes too long or was cut off.
# It writes to a file, because $(...) would also wait for whatever docker has started. macOS has no `timeout`.
ask_docker() {
    local asked watch code=0
    ANSWER=""
    TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/captain.XXXXXX")" || return 1
    (MSYS_NO_PATHCONV=1 exec docker "$@" </dev/null > "${TMP_FILE}") &
    asked=$!
    (
        set +e
        begin="${SECONDS}"
        while kill -0 "${asked}"; do
            if [ "$((SECONDS - begin))" -ge "${DOCKER_SECONDS}" ]; then
                kill "${asked}"
                sleep 1
                kill -9 "${asked}"
                break
            fi
            sleep 1
        done
    ) >/dev/null 2>&1 3>&- &
    watch=$!
    wait "${asked}" 2>/dev/null || code=$?
    kill "${watch}" 2>/dev/null || true
    wait "${watch}" 2>/dev/null || true
    ANSWER="$(cat "${TMP_FILE}" && echo .)" || code=1
    rm -f "${TMP_FILE}"
    TMP_FILE=""
    # After a signal: the time was over.
    [ "${code}" -le 128 ] || warn "docker didn't answer within ${DOCKER_SECONDS} seconds."
    [ "${code}" -eq 0 ] || return 1
    ANSWER="${ANSWER%.}"
    case "${ANSWER}" in "" | *"${NEWLINE}") ;; *) return 1 ;; esac
}

# find_mounts: set MOUNTED to a line "<owner><tab><folder>" for each folder of this host that a container mounts, with a
# line break before each. All containers count, whatever their state, because a stopped one can be started. Every
# line of docker's answers has its fixed place, so nothing that is missing or unexpected can pass for "no mount".
find_mounts() {
    local ids id line expected=container count=0 name="" type="" source="" volumes="" options="" device="" owner
    MOUNTED=""
    command -v docker >/dev/null 2>&1 || no_mounts "docker not found"
    ask_docker ps --all --quiet --no-trunc || no_mounts "could not list the containers. Is Docker running?"
    ids="${ANSWER}"
    set --
    while IFS= read -r id; do
        [ -z "${id}" ] || set -- "$@" "${id}"
    done <<<"${ids}"
    [ "$#" -gt 0 ] || return 0
    ask_docker container inspect --format '{{println "container" .Name}}{{range .Mounts}}{{println "type" .Type}}{{println "source" .Source}}{{println "volume" .Name}}{{end}}{{println "end"}}' "$@" \
        || no_mounts "could not read what the containers mount. If one was just removed, run this again"
    while IFS= read -r line; do
        case "${expected}:${line}" in
            container:) ;; # docker ends each answer with an empty line
            "container:container "?*) name="${line#container }"; name="${name#/}"; expected="type" ;;
            type:end) count=$((count + 1)); expected=container ;;
            "type:type "?*) type="${line#type }"; expected=source ;;
            "source:source "*) source="${line#source }"; expected=volume ;;
            "volume:volume "*)
                expected="type"
                case "${type}" in tmpfs | npipe) continue ;; esac # not a folder of the host
                if is_workspace "${source}"; then
                    MOUNTED="${MOUNTED}${NEWLINE}mounted by the container ${name}	${source}"
                elif [ -n "${source}" ] || [ "${type}" = bind ]; then
                    no_mounts "a mount of the container ${name} can't be read"
                fi
                if [ "${type}" = volume ] && [ -n "${line#volume }" ]; then volumes="${volumes}${name} ${line#volume }${NEWLINE}"; fi
                ;;
            *) no_mounts "docker's answer about the containers can't be read" ;;
        esac
    done <<<"${ANSWER}"
    [ "${expected}" = container ] && [ "${count}" -eq "$#" ] || no_mounts "docker's answer about the containers is incomplete"

    # A volume is docker's own folder, unless one of its options names a folder of the host.
    [ -n "${volumes}" ] || return 0
    set --
    while IFS= read -r line; do
        [ -z "${line}" ] || set -- "$@" "${line#* }"
    done <<<"${volumes}"
    # shellcheck disable=SC2016 # variables of docker's template
    ask_docker volume inspect --format '{{range $key, $value := .Options}}{{println "option" $key $value}}{{end}}{{println "end"}}' "$@" \
        || no_mounts "could not read the volumes of the containers"
    count=0
    while IFS= read -r line; do
        owner="${volumes%% *}"
        case "${line}" in
            "") ;;
            end)
                case ",${options}," in
                    *,bind,* | *,rbind,*) is_workspace "${device}" || no_mounts "a volume of the container ${owner} can't be read" ;;
                esac
                options="" device="" count=$((count + 1)) volumes="${volumes#*"${NEWLINE}"}"
                ;;
            "option "?*" "*)
                line="${line#option }"
                source="${line#* }"
                case "${line%% *}" in o) options="${source}" ;; device) device="${source}" ;; esac
                ! is_workspace "${source}" || MOUNTED="${MOUNTED}${NEWLINE}mounted by the container ${owner} as a volume	${source}"
                ;;
            *) no_mounts "docker's answer about the volumes can't be read" ;;
        esac
    done <<<"${ANSWER}"
    [ "${count}" -eq "$#" ] || no_mounts "docker's answer about the volumes is incomplete"
}

no_mounts() { die "$1. Without a full answer it is unknown what the containers mount, so no place counts as allowed."; }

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

# project_config: print the settings of the clone's main as one line; nothing without the file.
project_config() {
    local config
    git cat-file -e HEAD:.agenticwork.json 2>/dev/null || return 0
    config="$(git cat-file blob HEAD:.agenticwork.json)" || return 1
    printf '%s\n' "${config//${NEWLINE}/ }" # grep works by line, but JSON may break the line after a key
}

# project_problem: print why the settings of the clone's main allow no run; nothing if they do. Returns 1 if they
# can't be read.
project_problem() {
    local config allowed gate file=.agenticwork.json
    config="$(project_config)" || { echo "${file} could not be read"; return 1; }
    allowed="$(config_value "${config}" allowed false)" || { echo "${file} could not be searched"; return 1; }
    gate="$(config_value "${config}" merge_gate '"human"')" || { echo "${file} could not be searched"; return 1; }
    case "${allowed}${gate}" in
        *"${NEWLINE}"*) echo "${file} has captain.allowed or github.merge_gate more than once"; return 1 ;;
    esac
    if [ "${allowed}" != true ]; then
        echo "captain.allowed is ${allowed} in ${file} on main, not true. Only the human changes that, by merging a PR"
    elif [ "${gate}" != '"approval"' ]; then
        gate="${gate#\"}"
        echo "github.merge_gate is ${gate%\"} in ${file} on main, but a Captain needs approval (see: just setup-github)"
    fi
}

# project_gate_paths: print pr.gate_paths of the clone's main, one per line. This reads only plain strings: with an
# escape anywhere in the file, even a key could be spelled differently, so it stops there.
project_gate_paths() {
    local config found path file=.agenticwork.json key='"gate_paths"[[:space:]]*:' string='"[^"\\]*"' space='[[:space:]]*'
    config="$(project_config)" || die "${file} could not be read."
    case "${config}" in *\\*) die "${file} on main has a backslash, so pr.gate_paths can't be read safely here." ;; esac
    found="$(LC_ALL=C grep -oE "${key}" <<<"${config}")" || [ "$?" -eq 1 ] || die "${file} could not be searched."
    [ -n "${found}" ] || return 0
    case "${found}" in *"${NEWLINE}"*) die "${file} on main has pr.gate_paths more than once." ;; esac
    found="$(LC_ALL=C grep -oE "${key}${space}\\[${space}(${string}(${space},${space}${string})*${space})?\\]" <<<"${config}")" \
        || die "pr.gate_paths in ${file} on main is not a plain list of strings."
    found="$(LC_ALL=C grep -oE "${string}" <<<"${found#*:}")" || return 0 # an empty list
    while IFS= read -r path; do
        path="${path#\"}"
        path="${path%\"}"
        path="${path%/}"
        # Such an entry would never match a file.
        case "/${path}/" in
            *//* | */./* | */../* | *[[:cntrl:]]*) die "pr.gate_paths in ${file} on main has an entry that is no path in the repository: '${path}'." ;;
        esac
        printf '%s\n' "${path}"
    done <<<"${found}"
}

# require_permission: the conditions for a run that don't depend on the human's request.
require_permission() {
    local problem found role
    problem="$(project_problem)" || die "this project allows no Captain run: ${problem}."
    [ -z "${problem}" ] || refuse project "this project allows no Captain run: ${problem}."
    command -v gh >/dev/null 2>&1 || die "gh not found. Install the GitHub CLI: https://cli.github.com"
    role="$(github repo view "${REPO}" --json viewerPermission --jq '.viewerPermission // "NONE"')" \
        || die "could not read the role of your gh login on ${REPO}."
    [ "${role}" = ADMIN ] || refuse login "your gh login has the role ${role:-NONE} on ${REPO}, but a Captain needs admin rights."
    # One rule must have all three settings, as scripts/agent-github.sh requires before a push.
    found="$(github api --paginate "repos/${REPO}/rules/branches/main" --jq '.[] | select(.type == "pull_request") | .parameters
        | select((.required_approving_review_count | type == "number" and . >= 1)
            and .dismiss_stale_reviews_on_push == true and .require_last_push_approval == true) | "found"')" \
        || die "could not read the branch rules of main on ${REPO}."
    [ -n "${found}" ] || refuse "approval rule" "no active rule for main on ${REPO} requires an approval that a later push dismisses and that covers the last push. The human applies it with: just setup-github"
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
        *) echo "the scope is empty: name the specs, tasks or other work of the run"; return ;;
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

# write_private <name> <text>: create or replace a file in the state folder in one step. Only the user can read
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

# lock_state: only one register or start at a time may check the note and the record and write them. Otherwise a run
# could start for a clone that is just being replaced. mkdir fails if the folder is there, and that in one step. on_exit
# removes it.
lock_state() {
    local try
    for try in 1 2 3 4 5; do
        if mkdir "${RUN_DIR}/captain-lock" 2>/dev/null; then LOCK="${RUN_DIR}/captain-lock"; return; fi
        [ "${try}" -eq 5 ] || sleep 1
    done
    die "could not create ${RUN_DIR}/captain-lock. If it is there, another register or start is at work: run this again. If none is, one was killed: remove that empty folder."
}

unlock_state() {
    rmdir "${LOCK}" || die "could not remove ${LOCK}."
    LOCK=""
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
# after it, and the line break that docker adds, show that the answer is complete, whatever the label ends with.
find_container() {
    local wanted ids id facts state name label line all="" matches="" running=0
    CONTAINER="" CONTAINER_NAME=""
    command -v docker >/dev/null 2>&1 || die "docker not found."
    wanted="$(plain_path "$1")"
    ask_docker ps --all --quiet --no-trunc --filter label=devcontainer.local_folder \
        || die "could not list the containers. Is Docker running?"
    ids="${ANSWER}"
    while IFS= read -r id; do
        [ -n "${id}" ] || continue
        ask_docker container inspect --format \
            '{{println .State.Status}}{{println .Name}}{{index .Config.Labels "devcontainer.local_folder"}}.' "${id}" \
            || die "could not read the state of container ${id} from docker. If it was just removed, run this again."
        case "${ANSWER}" in *"${NEWLINE}"*"${NEWLINE}"*".${NEWLINE}") ;; *) ANSWER="" ;; esac
        facts="${ANSWER%".${NEWLINE}"}"
        state="${facts%%"${NEWLINE}"*}"
        facts="${facts#*"${NEWLINE}"}"
        name="${facts%%"${NEWLINE}"*}"
        name="${name#/}"
        label="${facts#*"${NEWLINE}"}"
        [ -n "${state}" ] && [ -n "${name}" ] || die "could not read the state of container ${id}: docker's answer is not complete."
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
    local wanted type source destination
    CHECKOUT=""
    wanted="$(plain_path "$1")"
    ask_docker container inspect --format \
        '{{range .Mounts}}{{println .Type}}{{println .Source}}{{println .Destination}}{{end}}' "${CONTAINER}" \
        || die "could not read the mounts of ${CONTAINER_NAME} from docker."
    while IFS= read -r type && IFS= read -r source && IFS= read -r destination; do
        [ "${type}" = bind ] || continue
        source="$(plain_path "${source}")"
        case "${wanted}" in
            "${source}" | "${source#/run/desktop/mnt/host}" | "${source#/host_mnt}") ;;
            *) continue ;;
        esac
        [ -z "${CHECKOUT}" ] || die "the container ${CONTAINER_NAME} mounts $1 more than once: at ${CHECKOUT} and ${destination}."
        CHECKOUT="${destination}"
    done <<<"${ANSWER}"
    [ -n "${CHECKOUT}" ] || die "the container ${CONTAINER_NAME} doesn't mount $1 itself, so its folder in there is unknown."
}

# kept_path <name>: print the path in a file of the state folder; nothing unless the file is exactly what write_private
# writes.
kept_path() {
    local file="${RUN_DIR}/$1" path="" more=""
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
        key_fits "${key}" || die "${OTHER_RUN}"
        for text; do
            case "${text}" in *"${RUN_KEY}"*) die "the arguments contain the key of the run. It must not get into the container." ;; esac
        done
    elif [ -n "${key}" ]; then
        die "$(why_no_run)"
    fi
}

OTHER_RUN="this key doesn't belong to the active run. If it was yours, another run has replaced it: you are a Buddy now."

# why_no_run: what to tell the owner of a key when load_run found no active run.
why_no_run() {
    case "${RUN_STATE}" in
        over) echo "there is no active run: its time limit has passed. You are a Buddy now." ;;
        damaged) echo "there is no active run: its record is damaged. You are a Buddy now." ;;
        *) echo "there is no active run that this key could belong to. You are a Buddy now." ;;
    esac
}

# --- frontmatter of a task (stdin = its file) ------------------------------------

# Copied from scripts/task-workflow.sh, whose check-approvals is the check in CI: both have to read a task the same
# way. That script needs a newer bash. tests/captain.bats compares the copies.

# The YAML frontmatter between the first two `---` lines (CRLF tolerated).
frontmatter() {
    awk '{ sub(/\r$/, "") } NR == 1 { if ($0 != "---") exit; next } $0 == "---" { exit } { print }'
}

# Shared awk helpers (pass -v q="'"): YAML comments start at a `#` that opens the line or follows
# whitespace, outside quotes. Stripping them matters for the CI guard: `status: completed  # x` is
# valid YAML that taskmd reads as `completed`, so it must not read as anything else here.
# shellcheck disable=SC2016 # awk program text, not shell expansions
AWK_YAML='
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function strip_comment(s,    i, c, inq) {
        inq = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (inq != "") { if (c == inq) inq = ""; continue }
            if (c == "\"" || c == q) { inq = c; continue }
            if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t]/)) return substr(s, 1, i - 1)
        }
        return s
    }
    function unquote(s,    f) {
        s = trim(s); f = substr(s, 1, 1)
        if (length(s) >= 2 && (f == "\"" || f == q) && substr(s, length(s), 1) == f) s = substr(s, 2, length(s) - 2)
        return s
    }
    # Print each item of a flow list body (without brackets), splitting on commas outside quotes.
    function emit_flow(s,    i, c, inq, item) {
        inq = ""; item = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (inq != "") { if (c == inq) inq = "" }
            else if (c == "\"" || c == q) inq = c
            else if (c == ",") { emit(item); item = ""; continue }
            item = item c
        }
        emit(item)
    }
    function emit(s) { s = unquote(s); if (s != "") print s }
'

# Value of a top-level scalar key, comments stripped and unquoted.
fm_scalar() {
    frontmatter | awk -v key="$1" -v q="'" "${AWK_YAML}"'
        index($0, key ":") == 1 { print unquote(strip_comment(substr($0, length(key) + 2))); exit }'
}

# One tag per line; accepts an inline `tags: [a, "b"]` list or a block `- a` list (comments ignored).
fm_tags() {
    frontmatter | awk -v q="'" "${AWK_YAML}"'
        intags {
            line = trim(strip_comment($0))
            if (line == "") next                                   # blank or comment-only line
            if (substr(line, 1, 1) == "-") { emit(substr(line, 2)); next }
            intags = 0
        }
        /^tags:/ {
            rest = trim(strip_comment(substr($0, 6)))
            if (rest == "") { intags = 1; next }
            if (substr(rest, 1, 1) == "[") { rest = substr(rest, 2); sub(/\][ \t]*$/, "", rest) }
            emit_flow(rest)
        }'
}

# has_tag <tag> < file; buffered so `grep -q` exiting early never trips pipefail.
has_tag() {
    local tags
    tags="$(fm_tags)"
    grep -Fxq -- "$1" <<<"${tags}"
}

# --- the conditions for a merge (spec 0004 §4.5) ---------------------------------

# They are about one commit, PR_SHA, against the commit MAIN. The branch is only read as data from git's objects:
# it is never checked out, and nothing on it runs or configures anything. All settings come from main.
#
# check_pr sets PR_* for whoever merges afterwards.
PR_SHA="" PR_REVIEWER="" REPAIRS_MAIN=0
PR_BRANCH="" PR_AUTHOR="" PR_OWN="" PR_LOGIN="" PR_METHOD="" PR_GATES=""
MAIN="" CHANGED="" RULES=""

# load_pr: read the PR, once, and check what GitHub says about it. Nothing later asks for its head again.
load_pr() {
    local facts login state draft base fork head mergeable
    facts="$(github pr view "${PR}" -R "${REPO}" --json state,isDraft,baseRefName,isCrossRepository,headRefOid,mergeable,author,headRefName \
        --jq '[.state, .isDraft, .baseRefName, .isCrossRepository, .headRefOid, .mergeable, .author.login, .headRefName] | map(tostring) | .[]')" \
        || die "could not read PR #${PR} of ${REPO}."
    {
        read -r state && read -r draft && read -r base && read -r fork && read -r head && read -r mergeable \
            && read -r PR_AUTHOR && read -r PR_BRANCH && ! read -r _
    } <<<"${facts}" || die "GitHub's answer about PR #${PR} is not what was asked for."
    { is_sha "${head}" && is_boolean "${draft}" && is_boolean "${fork}" && is_word "${state}" && is_word "${mergeable}" \
        && is_word "${base}" && is_word "${PR_AUTHOR}" && is_word "${PR_BRANCH}"; } \
        || die "GitHub's answer about PR #${PR} is incomplete."
    { login="$(github api user --jq .login)" && is_word "${login}"; } || die "could not read the name of your gh login."
    PR_LOGIN="${login}" PR_OWN=no
    [ "$(lower "${PR_AUTHOR}")" != "$(lower "${login}")" ] || PR_OWN=yes

    [ "${state}" = OPEN ] || refuse state "it is ${state}, not open."
    [ "${draft}" = false ] || refuse draft "it is a draft."
    [ "${base}" = main ] || refuse base "it targets ${base}, not main."
    [ "${fork}" = false ] || refuse fork "it comes from a fork."
    case "${PR_BRANCH}" in
        task/?* | plan/?* | fix/?*) ;;
        *) refuse branch "${PR_BRANCH} is not a task/*, plan/* or fix/* branch." ;;
    esac
    [ "${head}" = "${PR_SHA}" ] || refuse head "its head is ${head}, not the reviewed ${PR_SHA}. Review it again."
    case "${mergeable}" in
        MERGEABLE) ;;
        UNKNOWN) refuse mergeable "GitHub hasn't worked out yet whether it can be merged. Run this again in a moment." ;;
        *) refuse mergeable "GitHub reports it as ${mergeable}." ;;
    esac
}

# is_word <text>: whether a field of an answer has a value. jq prints a missing one as null.
is_word() { [ -n "$1" ] && [ "$1" != null ]; }

# fetch_pr: get the commit from GitHub, without a branch or tag for it, and set MAIN and CHANGED.
fetch_pr() {
    local fetched
    [ "$(git rev-parse --is-shallow-repository)" = false ] \
        || die "${ROOT} is a shallow clone, so the changes of a PR can't be determined. Run: git -C ${ROOT} fetch --unshallow"
    MAIN="$(git rev-parse --verify "refs/remotes/origin/main^{commit}")" || die "could not read main."
    git fetch --quiet --no-tags --no-recurse-submodules origin "refs/pull/${PR}/head" || die "could not fetch PR #${PR} from GitHub."
    fetched="$(git rev-parse --verify "FETCH_HEAD^{commit}")" || die "could not read the fetched commit of PR #${PR}."
    [ "${fetched}" = "${PR_SHA}" ] || refuse head "its head on GitHub is ${fetched} now, not the reviewed ${PR_SHA}. Review it again."
    CHANGED="$(changed_files)" || exit 1
}

# changed_files: print every file that PR_SHA changes since it left main, one per line, with ? for control
# characters. A renamed file counts under both names. After merges in both directions there can be several commits
# where it left main, and git diff would pick one of them; here all count.
changed_files() {
    local bases base
    bases="$(git merge-base --all "${MAIN}" "${PR_SHA}")" || die "PR #${PR} has no commit in common with main."
    for base in ${bases}; do
        git --literal-pathspecs diff --name-only --no-renames -z --no-ext-diff --no-textconv --ignore-submodules=none \
            "${base}" "${PR_SHA}" -- || die "could not compare ${PR_SHA} with main."
    done | LC_ALL=C tr '\000\001-\037\177' '\n[?*]' | LC_ALL=C sort -u
}

# matching_files <paths> <names> [skills-exempt]: print the files of stdin, one per line, that
#   - are one of the paths, are in one, or stand in the place of a folder above one, as a link would, or
#   - have one of the names as a file or folder anywhere in their path. With skills-exempt, the folder .agents at the
#     root doesn't count for a file inside .agents/skills/<name>/, unless the name is captain.
# Upper and lower case count as the same, because the file systems of macOS and Windows ignore it. Only the exemption
# needs its exact spelling. One awk reads everything, because Git Bash starts processes slowly.
matching_files() {
    WANTED="$1" NAMES="$2" EXEMPT="${3:-}" LC_ALL=C awk '
        BEGIN {
            count = split(tolower(ENVIRON["WANTED"]), wanted, "\n")
            n = split(tolower(ENVIRON["NAMES"]), list, "\n")
            for (i = 1; i <= n; i++) names[list[i]] = 1
        }
        $0 == "" { next }
        {
            file = tolower($0)
            for (i = 1; i <= count; i++) {
                if (wanted[i] == "") continue
                if (file == wanted[i] || index(file, wanted[i] "/") == 1 || index(wanted[i], file "/") == 1) { print; next }
            }
            parts = split($0, part, "/")
            skill = parts > 3 && part[1] == ".agents" && part[2] == "skills" && tolower(part[3]) != "captain"
            for (i = (ENVIRON["EXEMPT"] == "skills-exempt" && skill) ? 2 : 1; i <= parts; i++)
                if (tolower(part[i]) in names) { print; next }
        }'
}

indented() { sed 's/^/  /'; }

require_unprotected() {
    local found
    found="$(matching_files "${PROTECTED_PATHS}" "${AGENT_FILES}" skills-exempt <<<"${CHANGED}")" || die "could not search the changed files."
    [ -z "${found}" ] || refuse "protected files" "it changes files that set the Captain's own limits, steer the agents or set up the container, so the human merges it:
$(indented <<<"${found}")"
}

# is_task_file <path>: the same files as in scripts/task-workflow.sh.
is_task_file() {
    case "/$1" in
        */.worklogs/* | */README.md) return 1 ;;
        *.md) return 0 ;;
        *) return 1 ;;
    esac
}

# find_tasks <commit> <id>: print the blob of each task file with this id. git grep only narrows them down.
find_tasks() {
    local file text id
    { git grep -l -z -a -F -e id: --and -e "$2" "$1" -- tasks || [ "$?" -eq 1 ]; } | while IFS= read -r -d '' file; do
        is_task_file "${file#*:}" || continue
        { text="$(git cat-file blob "${file}")" && id="$(fm_scalar id <<<"${text}")"; } || exit 1
        [ "${id}" != "$2" ] || git rev-parse --verify "${file}" || exit 1
    done
}

# completed_human_tasks: print the tasks that are tagged human and not completed on main, but completed at PR_SHA.
# A moved task is found by its id, and one with a new id by its file.
completed_human_tasks() {
    local file text id status blobs blob
    { git diff --name-only --no-renames --diff-filter=d -z --no-ext-diff --no-textconv --ignore-submodules=none \
        "${MAIN}" "${PR_SHA}" -- tasks || die "could not compare the tasks of ${PR_SHA} with main."; } \
        | while IFS= read -r -d '' file; do
        is_task_file "${file}" || continue
        { text="$(git cat-file blob "${PR_SHA}:${file}")" && id="$(fm_scalar id <<<"${text}")" \
            && status="$(fm_scalar status <<<"${text}")"; } || die "could not read ${file//[[:cntrl:]]/?} at ${PR_SHA}."
        case "${id:+${status}}" in
            completed) ;;
            pending | in-progress | in-review | blocked | cancelled) continue ;;
            *) die "can't tell the id and status of the task in ${file//[[:cntrl:]]/?} at ${PR_SHA}." ;;
        esac
        blobs="$(find_tasks "${MAIN}" "${id}")" || die "could not search the tasks of main."
        blobs="${blobs} $(git rev-parse --verify --quiet "${MAIN}:${file}" || true)"
        for blob in ${blobs}; do
            { text="$(git cat-file blob "${blob}")" && status="$(fm_scalar status <<<"${text}")"; } || die "could not read a task of main."
            if [ "${status}" != completed ] && has_tag human <<<"${text}"; then
                printf '%s (%s)\n' "${id}" "${file//[[:cntrl:]]/?}"
                break
            fi
        done
    done
}

require_no_human_task() {
    local found
    found="$(completed_human_tasks)" || exit 1
    [ -z "${found}" ] || refuse "human task" "it completes tasks with the tag human, so the human merges it:
$(indented <<<"${found}")"
}

# require_review: someone other than the author reviewed the commit. For a task that is the Reviewer, whose verdict
# is the tag approved. Everything else needs the name of a reviewer, and that the review took place is the Captain's word.
require_review() {
    local id blobs text status exact="name the one who reviewed exactly this commit with --reviewer"
    if [ -z "${PR_REVIEWER}" ] && [ "${PR_OWN}" = yes ]; then
        refuse review "${PR_AUTHOR} is your own account, so ${exact}."
    fi
    case "${PR_BRANCH}" in
        task/*) id="${PR_BRANCH#task/}" ;;
        *) [ -n "${PR_REVIEWER}" ] || refuse review "for ${PR_BRANCH}, ${exact}."; return ;;
    esac
    # The longest matching id owns the branch, as in scripts/agent-flow.sh, and the ids are those of main.
    blobs=""
    while [ -z "${blobs}" ]; do
        case "${id}" in
            ?*-*) id="${id%-*}" ;;
            *) refuse review "main has no task that ${PR_BRANCH} could belong to." ;;
        esac
        blobs="$(find_tasks "${MAIN}" "${id}")" || die "could not search the tasks of main."
    done
    case "${blobs}" in *"${NEWLINE}"*) die "main has more than one task ${id}." ;; esac
    { text="$(git cat-file blob "${blobs}")" && status="$(fm_scalar status <<<"${text}")"; } || die "could not read task ${id} on main."
    [ "${status}" != completed ] || [ -n "${PR_REVIEWER}" ] \
        || refuse review "task ${id} is completed on main already, so its approval belongs to an earlier PR: ${exact}."

    blobs="$(find_tasks "${PR_SHA}" "${id}")" || die "could not search the tasks at ${PR_SHA}."
    [ -n "${blobs}" ] || refuse review "task ${id} is missing at ${PR_SHA}."
    case "${blobs}" in *"${NEWLINE}"*) die "there is more than one task ${id} at ${PR_SHA}." ;; esac
    { text="$(git cat-file blob "${blobs}")" && status="$(fm_scalar status <<<"${text}")"; } || die "could not read task ${id} at ${PR_SHA}."
    [ "${status}" = completed ] || refuse review "task ${id} is ${status:-without a status} at ${PR_SHA}, not completed."
    has_tag approved <<<"${text}" || refuse review "task ${id} doesn't have the tag approved at ${PR_SHA}."
}

# load_rules: set RULES to one line for each required check on main, "check <app id> <name>", with 0 if any app may
# report it, and one for each rule about the merge method, "methods <method>...". Names are JSON strings, so each is
# one line, and two different ones never look the same. "queue" stands for a merge queue.
load_rules() {
    RULES="$(github api --paginate "repos/${REPO}/rules/branches/main" --jq '.[]
        | if .type == "required_status_checks" then
            .parameters.required_status_checks[] | "check \(.integration_id // 0) \(.context | tojson)"
          elif .type == "pull_request" then .parameters.allowed_merge_methods // empty | "methods \(join(" "))"
          elif .type == "required_linear_history" then "methods squash rebase"
          elif .type == "merge_queue" then "queue"
          else empty end')" || die "could not read the branch rules of main on ${REPO}."
}

# commit_checks <commit>: print the latest result of each check on it, "<app id> <state> <name>". The commit statuses
# of older CI systems count as those of an app called status. gh filters page by page, so the latest one is found here.
# A run that is still queued has no start time, and is the latest.
commit_checks() {
    local runs statuses
    runs="$(github api --paginate "repos/${REPO}/commits/$1/check-runs?per_page=100" --jq '.check_runs[]
        | "\(.app.id // "none") \(if .status != "completed" then "pending" else .conclusion // "unknown" end) \(.started_at // "9999") \(.id) \(.name | tojson)"')" \
        || die "could not read the checks of $1."
    statuses="$(github api --paginate "repos/${REPO}/commits/$1/status?per_page=100" --jq '.statuses[]
        | "status \(.state) \(.updated_at) \(.id) \(.context | tojson)"')" || die "could not read the commit statuses of $1."
    printf '%s\n%s\n' "${runs}" "${statuses}" | LC_ALL=C awk '
        NF >= 5 {
            name = $0
            for (i = 1; i <= 4; i++) name = substr(name, index(name, " ") + 1)
            key = $1 " " name
            if (!(key in state) || ($3 "") > (started[key] "") || (($3 "") == (started[key] "") && $4 + 0 > id[key])) {
                state[key] = $2; started[key] = $3; id[key] = $4 + 0; app[key] = $1; names[key] = name
            }
        }
        END { for (key in state) print app[key], state[key], names[key] }'
}

# check_state <checks> <app id> <name>: print the state of a required check: failed, pending, skipped, success, or
# missing. If any app may report it and several did, the worst counts. A run of another app than the required one doesn't.
check_state() {
    WANTED="$3" LC_ALL=C awk -v app="$2" '
        BEGIN { split("success skipped pending failed", label, " ") }
        {
            name = $0
            for (i = 1; i <= 2; i++) name = substr(name, index(name, " ") + 1)
            if (name != ENVIRON["WANTED"] || (app != "0" && $1 != app)) next
            rank = 4
            if ($2 == "success") rank = 1
            else if ($2 == "skipped" || $2 == "neutral") rank = 2
            else if ($2 == "pending") rank = 3
            if (rank > worst) worst = rank
        }
        END { print (worst ? label[worst] : "missing") }' <<<"$1"
}

# required_checks <commit>: print "<state> <name>" for each check that main requires.
required_checks() {
    local checks kind app name state
    checks="$(commit_checks "$1")" || exit 1
    while read -r kind app name; do
        [ "${kind}" = check ] || continue
        state="$(check_state "${checks}" "${app}" "${name}")" || die "could not judge the check ${name}."
        printf '%s %s\n' "${state}" "${name}"
    done <<<"${RULES}"
}

# require_checks: on the PR's commit every required check is green.
require_checks() {
    local results state name bad=""
    results="$(required_checks "${PR_SHA}")" || exit 1
    # An empty list must not count as "all are green".
    [ -n "${results}" ] || refuse checks "the rulesets of main require no checks. The human applies them with: just setup-github"
    while read -r state name; do
        [ "${state}" = success ] || bad="${bad}${NEWLINE}  ${name}: ${state}"
    done <<<"${results}"
    [ -z "${bad}" ] || refuse checks "not every required check is green on ${PR_SHA}:${bad}"
}

# require_sound_main: no required check has failed on main. One that is still running there doesn't stop the merge,
# and neither does one that main never gets, but both are named.
require_sound_main() {
    local results state name failed="" open=""
    results="$(required_checks "${MAIN}")" || exit 1
    while read -r state name; do
        case "${state}" in
            success) ;;
            failed) failed="${failed}${NEWLINE}  ${name}" ;;
            *) open="${open}${NEWLINE}  ${name}: ${state}" ;;
        esac
    done <<<"${results}"
    [ -z "${failed}" ] || refuse main "required checks have failed on main, commit ${MAIN}. For the PR that repairs it, add --repairs-main:${failed}"
    [ -z "${open}" ] || warn "not every required check is green on main, commit ${MAIN}, but none has failed:${open}"
}

# require_no_queue: with a merge queue, gh pr merge would turn on auto-merge instead of merging this commit.
require_no_queue() {
    case "${NEWLINE}${RULES}${NEWLINE}" in
        *"${NEWLINE}queue${NEWLINE}"*) refuse "merge queue" "main has a merge queue, and a Captain merges only directly. The human merges it." ;;
    esac
}

# choose_method: set PR_METHOD to the first method that the repository and every rule of main allow.
choose_method() {
    local settings method allowed rest kind methods
    settings="$(github repo view "${REPO}" --json mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed \
        --jq '"\(.mergeCommitAllowed) \(.squashMergeAllowed) \(.rebaseMergeAllowed)"')" || die "could not read the settings of ${REPO}."
    rest="${settings} "
    for method in merge squash rebase; do
        allowed="${rest%% *}"
        rest="${rest#* }"
        is_boolean "${allowed}" || die "could not read which merge methods ${REPO} allows."
        while read -r kind methods; do
            [ "${kind}" = methods ] || continue
            case " ${methods} " in *" ${method} "*) ;; *) allowed=false ;; esac
        done <<<"${RULES}"
        if [ "${allowed}" = true ]; then PR_METHOD="${method}"; return; fi
    done
    refuse "merge method" "the rulesets of main and the settings of ${REPO} have no merge method in common."
}

# find_gate_changes: set PR_GATES to the changed files that decide what the checks verify, or that steer the agents.
find_gate_changes() {
    local own
    own="$(project_gate_paths)" || exit 1
    PR_GATES="$(matching_files "${GATE_PATHS}${NEWLINE}${own}" "${AGENT_FILES}" <<<"${CHANGED}")" || die "could not search the changed files."
}

# check_pr <run key>: return only if PR_SHA of PR may be merged now. It changes nothing on GitHub.
check_pr() {
    require_clone
    update_clone
    load_run
    run_is_active || refuse run "$(why_no_run)"
    key_fits "$1" || refuse run "${OTHER_RUN}"
    require_permission
    load_pr
    fetch_pr
    require_unprotected
    require_no_human_task
    require_review
    find_gate_changes
    load_rules
    require_no_queue
    choose_method
    require_checks
    if [ "${REPAIRS_MAIN}" -eq 0 ]; then require_sound_main; fi
}

# --- the merge -------------------------------------------------------------------

# After check_pr nothing is decided anew: every write names PR_SHA, so GitHub refuses it for any other commit, and the
# PR is read again only to find out what became of the merge.
#
# From the first write on, STAGE is set. Whatever ends the script then, on_exit first settles what is open: a merge
# that isn't confirmed must leave no valid approval, because the agents' account could merge with it. Only kill -9 or
# a crash of the host can prevent that.
STAGE="" REVIEW="" REVIEW_ID="" MERGE_CALL=none
WHY="captain.sh was interrupted." # why the PR isn't merged
WITHDRAW_ERROR=""
# The start of every review. withdraw_approval finds a Captain's approvals by it, because the human uses the same
# account. It stands in a jq string, so it has no quotes or backslashes.
CAPTAIN_MARK="**A Captain wrote this review, not the human whose account it is shown under.**"

# GitHub's answers can lag behind a write.
pause() { sleep 2; }

# as_code <text of one line>: print it as Markdown code, in which nothing is a mention, a link or formatting. The
# fence has to be longer than any row of backticks in the text.
as_code() {
    local fence='`' pad=""
    while :; do
        case "$1" in *"${fence}"*) fence="${fence}\`" ;; *) break ;; esac
    done
    # Markdown removes one space on each side again.
    case "$1" in *'`'* | ' '* | *' ') pad=" " ;; esac
    printf '%s%s%s%s%s\n' "${fence}" "${pad}" "$1" "${pad}" "${fence}"
}

# review_text: print the text for GitHub. --review comes last and unchanged, so an open code block or comment in it
# can't hide the rest.
review_text() {
    local file
    printf '%s A Captain is a host assistant that the human has asked to do the work named as the scope below (ADR-0015, ADR-0016).\n\n' "${CAPTAIN_MARK}"
    printf -- '- Reviewed commit: %s\n' "${PR_SHA}"
    if [ -n "${PR_REVIEWER}" ]; then
        printf -- '- Also reviewed by: %s, as the Captain states\n' "$(as_code "${PR_REVIEWER}")"
    else
        printf -- '- Also reviewed by: the Reviewer of the task, whose verdict is the tag %s at this commit\n' "$(as_code approved)"
    fi
    printf -- '- Scope of the run: %s\n' "$(as_code "${RUN_SCOPE}")"
    [ "${REPAIRS_MAIN}" -eq 0 ] || printf -- '- Failed checks of main were not considered, because this PR is meant to repair main.\n'
    if [ -n "${PR_GATES}" ]; then
        printf -- '- Gate changes:\n'
        while IFS= read -r file; do printf '  - %s\n' "$(as_code "${file}")"; done <<<"${PR_GATES}"
    else
        printf -- '- Gate changes: none\n'
    fi
    printf '\n---\n\n%s' "${REVIEW}"
}

# post_review <APPROVE|COMMENT> <text>: leave a review of PR_SHA and set REVIEW_ID. Returns 1 with WHY if that isn't
# confirmed; GitHub may have it all the same. gh's reason is on stderr by then. The text goes through stdin, so no shell and no option of gh reads it.
post_review() {
    local answer state=APPROVED id
    [ "$1" = APPROVE ] || state=COMMENTED
    if ! answer="$(printf '%s' "$2" | github api --method POST "repos/${REPO}/pulls/${PR}/reviews" \
        -f commit_id="${PR_SHA}" -f event="$1" -F body=@- --jq '"\(.id) \(.state) \(.commit_id)"')"; then
        WHY="the review could not be posted. The reason that gh gave is above."
        return 1
    fi
    id="${answer%% *}"
    if ! is_digits "${id}" || [ "${answer}" != "${id} ${state} ${PR_SHA}" ]; then
        WHY="GitHub's answer to the review is not what was asked for."
        return 1
    fi
    REVIEW_ID="${id}"
}

# merge_commit: merge PR_SHA. Returns 1 with WHY if gh fails.
# gh sends the same request with and without --admin. Without it, gh itself stops if GitHub reports the PR as blocked,
# and it may be the only one to stop: GitHub knows that this login may bypass the approval. So the merge of an agents'
# PR has to go through gh pr merge and not through the API.
# With -R gh leaves the clone and the branches alone, and without a terminal or stdin it asks nothing.
merge_commit() {
    local try=1 says
    set -- pr merge "${PR}" -R "${REPO}" "--${PR_METHOD}" --match-head-commit "${PR_SHA}"
    [ "${PR_OWN}" != yes ] || set -- "$@" --admin
    MERGE_CALL=sent
    while ! says="$(GH_PROMPT_DISABLED=1 github "$@" 2>&1 >/dev/null </dev/null)"; do
        # gh's advice to use --auto or --admin is not for a Captain.
        WHY="$(sed -e '/^To have the pull request merged after /d' -e '/^To use administrator privileges /d' <<<"${says}")"
        WHY="${WHY:-gh gave no reason.}"
        [ "${PR_OWN}" = no ] && [ "${try}" -lt 4 ] || return 1
        # GitHub can need a moment until the approval counts. In both cases nothing was merged.
        case "${says}" in
            *"the base branch policy prohibits the merge"* | *"approving review is required"*) ;;
            *) return 1 ;;
        esac
        try=$((try + 1))
        pause
    done
    MERGE_CALL=succeeded
    WHY="gh reported no error, but the PR is still open."
}

# merge_state: print what became of the PR: merged (at PR_SHA), other (merged at another commit), closed, open, or
# unknown if GitHub gives no usable answer.
merge_state() {
    local try facts state=unknown
    for try in 1 2 3; do
        [ "${try}" -eq 1 ] || pause
        state=unknown
        facts="$(github pr view "${PR}" -R "${REPO}" --json state,headRefOid --jq '"\(.state) \(.headRefOid)"')" || continue
        is_sha "${facts#* }" || continue
        case "${facts}" in
            "MERGED ${PR_SHA}") state=merged; break ;;
            "MERGED "*) state=other; break ;;
            "CLOSED "*) state=closed; break ;;
            "OPEN "*) state=open; [ "${MERGE_CALL}" = succeeded ] || break ;; # otherwise the answer may be late
        esac
    done
    printf '%s\n' "${state}"
}

# captain_approvals: print the IDs of the valid approvals of this PR that a Captain gave with this login.
captain_approvals() {
    local found id login
    found="$(github api --paginate "repos/${REPO}/pulls/${PR}/reviews?per_page=100" --jq '.[]
        | select(.state == "APPROVED" and (.body // "" | startswith("'"${CAPTAIN_MARK}"'"))) | "\(.id) \(.user.login)"')" || return 1
    while read -r id login; do
        if is_digits "${id}" && [ "$(lower "${login}")" = "$(lower "${PR_LOGIN}")" ]; then printf '%s\n' "${id}"; fi
    done <<<"${found}"
}

dismiss() {
    WITHDRAW_ERROR="$(github api --method PUT "repos/${REPO}/pulls/${PR}/reviews/$1/dismissals" --silent -f event=DISMISS \
        -f message="Withdrawn by captain.sh, because the merge of this commit was not confirmed." 2>&1 >/dev/null </dev/null)"
}

# withdraw_approval: dismiss every valid approval by a Captain. Returns 1 if one may still be valid. A dismissal that
# fails is no error in itself, because a push may have voided the approval already (HTTP 422). The list decides.
withdraw_approval() {
    local try ids id left done=" "
    for try in 1 2 3 4; do
        [ "${try}" -eq 1 ] || pause
        case "${done}" in
            *" ${REVIEW_ID} "*) ;;
            *) if [ -n "${REVIEW_ID}" ] && dismiss "${REVIEW_ID}"; then done="${done}${REVIEW_ID} "; fi ;;
        esac
        if ! ids="$(captain_approvals)"; then
            if [ -n "${REVIEW_ID}" ]; then
                case "${done}" in *" ${REVIEW_ID} "*) return 0 ;; esac
            fi
            continue
        fi
        left=0
        for id in ${ids}; do
            case "${done}" in *" ${id} "*) continue ;; esac # the list may be late
            if dismiss "${id}"; then done="${done}${id} "; else left=1; fi
        done
        [ "${left}" -eq 0 ] || continue
        # Without an answer to the review it can still arrive, so an empty list counts only at the third look.
        if [ -n "${REVIEW_ID}" ] || [ "${done}" != " " ] || [ "${try}" -ge 3 ]; then return 0; fi
    done
    return 1
}

# settle_merge <exit code if the PR isn't merged>: find out what became of the merge, withdraw the approval unless the
# commit is merged, and report. Returns the exit code. It can be called again if it was interrupted.
settle_merge() {
    local code="$1" state withdrawn="" url="https://github.com/${REPO}/pull/${PR}"
    state="$(merge_state)"
    if [ "${state}" != merged ]; then
        if [ "${PR_OWN}" = no ]; then
            info "The merge is not confirmed. Withdrawing the approval, please wait."
            withdrawn=yes
            withdraw_approval || withdrawn=no
        fi
        # A call that timed out may have merged in the meantime.
        state="$(merge_state)"
        [ "${state}" != merged ] || [ -z "${withdrawn}" ] || warn "GitHub merged PR #${PR} only after the script had begun to withdraw the approval."
    fi
    STAGE=""
    case "${state}" in
        merged)
            info "PR #${PR} is merged at ${PR_SHA}."
            return 0
            ;;
        unknown)
            code=1
            problem "it is unknown whether PR #${PR} was merged, because GitHub gives no usable answer. Look at ${url} before you do anything else. The merge ended with: ${WHY}"
            ;;
        other)
            code=1
            problem "PR #${PR} was merged at another commit, not at the reviewed ${PR_SHA}, and not by this call. Look at ${url}"
            ;;
        *)
            if [ "${MERGE_CALL}" = succeeded ]; then
                code=1
                WHY="${WHY} It may be in a merge queue, or have auto-merge turned on: look at ${url}"
            fi
            problem "PR #${PR} was not merged: ${WHY}"
            ;;
    esac
    case "${withdrawn}" in
        yes) info "The approval is withdrawn: no approval by a Captain is valid on PR #${PR}." ;;
        no)
            code=1
            problem "the approval may still be valid, so PR #${PR} could be merged with it. Withdrawing it failed: ${WITHDRAW_ERROR:-the reviews could not be read.}
Tell the human now. To remove it, open ${url}, and choose \"Dismiss review\" in the menu next to the approval, in the box above the merge button.${REVIEW_ID:+ Or run:
  gh api --method PUT repos/${REPO}/pulls/${PR}/reviews/${REVIEW_ID}/dismissals -f event=DISMISS -f message=Withdrawn}"
            ;;
    esac
    return "${code}"
}

problem() { printf 'ERROR: captain.sh: %s\n' "$*" >&2; }

# on_exit: runs at every end of the script, also after a signal.
# shellcheck disable=SC2329 # called by the trap in main
on_exit() {
    local code=$?
    set +e
    [ -z "${TMP_FILE}" ] || rm -f "${TMP_FILE}"
    [ -z "${LOCK}" ] || rmdir "${LOCK}"
    if [ -n "${STAGE}" ]; then
        # No second Ctrl-C and no closed terminal may stop this. gh inherits it.
        trap '' HUP INT TERM PIPE
        settle_merge 1
    fi
    exit "${code}"
}

# --- commands --------------------------------------------------------------------

register_command() {
    local workspace="" damaged=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --workspace)
                [ "$#" -ge 2 ] || usage_error "$1 needs a value."
                workspace="$2"
                shift 2
                ;;
            *) usage_error "unknown argument: ${1%%=*}" ;;
        esac
    done
    is_workspace "${workspace}" || usage_error "--workspace needs the absolute path of the project's folder on the host."

    find_clone
    refuse_during_run
    require_place "${workspace}"
    require_own_objects
    enter_clone
    [ ! -d "${RUN_DIR}/captain-clone" ] || die "${RUN_DIR}/captain-clone is a folder. Remove it."
    (umask 077; mkdir -p "${RUN_DIR}") || die "could not create ${RUN_DIR}."
    lock_state
    refuse_during_run # one can have started since
    is_noted || true # sets NOTED
    if [ -z "${NOTED}" ] && { [ -e "${RUN_DIR}/captain-clone" ] || [ -L "${RUN_DIR}/captain-clone" ]; }; then damaged=1; fi
    write_private captain-workspace "${workspace}"
    write_private captain-clone "${ROOT}"
    unlock_state
    info "The Captain's clone for ${REPO} is ${ROOT} from now on."
    if [ "${damaged}" -eq 1 ]; then
        warn "it replaces a damaged note, so an earlier place is unknown."
    elif [ -n "${NOTED}" ] && [ "${NOTED}" != "${ROOT}" ]; then
        info "It replaces ${NOTED}, where captain.sh no longer runs. Nothing was deleted there."
    fi
}

refuse_during_run() {
    load_run
    ! run_is_active || die "a run is active, so the place of the clone can't change now. Stop the run first.
$(describe_run)"
}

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

    find_clone
    require_note
    require_place "${workspace}" # a container can have been created since register
    require_own_objects
    enter_clone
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
    # Two starts at the same moment both get here, one after the other. The later one wins, and the other key is
    # refused from then on.
    lock_state
    is_noted || other_clone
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
    if ! is_noted; then
        # Only if somebody removed the lock. A run for a clone that isn't noted must not stay.
        ! key_fits "${key}" || rm -f "${RUN_DIR}/captain-run" || die "could not remove ${RUN_DIR}/captain-run."
        other_clone
    fi
    unlock_state
    if ! run_is_active || ! key_fits "${key}"; then
        die "the new record is not there. Another start may have replaced it: see status."
    fi
    info "Captain run started for ${REPO}. Its key is on the next line; stop needs it."
    describe_run >&2
    printf '%s\n' "${key}"
}

other_clone() { die "another clone was registered in the meantime, so no run was started here: ${NOTED:-the note is damaged}."; }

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
    echo "Clone: ${ROOT}"
    case "${RUN_STATE}" in
        active) echo "Mode: Captain"; describe_run ;;
        none) echo "Mode: Buddy (no run)" ;;
        over) echo "Mode: Buddy (the last run is over: its time limit has passed)"; describe_run ;;
        damaged) echo "Mode: Buddy (the record of the last run is damaged, so it doesn't count)" ;;
    esac
    # Only start updates the clone and looks at GitHub's rules.
    problem="$(project_problem)" || true # the text says that it couldn't be read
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
        workspace="$(kept_path captain-workspace)"
        [ -n "${workspace}" ] || die "no usable path is kept from an earlier register or start. Name the project's folder on the host with --workspace."
    fi
    find_container "${workspace}"
    find_checkout "${workspace}"
    # No -t: a terminal would put carriage returns into the output. No -i: see docker_cli. No login shell is needed
    # to find just and herdr, and no shell at all means that nothing expands the arguments.
    docker_cli exec -w "${CHECKOUT}" "${CONTAINER}" "${program}" "$@" || code=$?
    [ "${code}" -eq 0 ] || info "docker exec returned ${code} for '${program} $1' in ${CONTAINER_NAME}. This is not an error of captain.sh."
    exit "${code}"
}

# pr_command <check-pr|merge> <argument>...
pr_command() {
    local command="$1" key="" pr="" sha=""
    shift
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --key | --reviewer)
                [ "$#" -ge 2 ] || usage_error "$1 needs a value."
                if [ "$1" = --key ]; then key="$2"; else
                    case "$2" in
                        *[[:cntrl:]]*) usage_error "--reviewer must be one line without control characters." ;;
                        *[![:space:]]*) PR_REVIEWER="$2" ;;
                        *) usage_error "--reviewer needs a name." ;;
                    esac
                fi
                shift 2
                ;;
            --repairs-main) REPAIRS_MAIN=1; shift ;;
            --review)
                [ "${command}" = merge ] || usage_error "unknown option: --review"
                [ "$#" -ge 2 ] || usage_error "--review needs a value."
                REVIEW="$2"
                shift 2
                ;;
            -*) usage_error "unknown option: ${1%%=*}" ;; # what follows could be the key
            *)
                if [ -z "${pr}" ]; then pr="$1"; elif [ -z "${sha}" ]; then sha="$1"; else
                    usage_error "${command} takes one PR and one commit."
                fi
                shift
                ;;
        esac
    done
    case "${pr}" in 0*) usage_error "the PR must be a plain number." ;; esac
    is_digits "${pr}" && [ "${#pr}" -le 10 ] || usage_error "the PR must be a plain number."
    is_sha "${sha}" || usage_error "the commit must be the full ID of 40 characters, 0-9 and a-f."
    [ -n "${key}" ] || usage_error "${command} needs --key <run key>."

    if [ "${command}" = merge ]; then
        case "${REVIEW}" in
            *[![:space:]]*) ;;
            *) usage_error "merge needs --review with what you checked and found." ;;
        esac
    fi

    PR="${pr}" PR_SHA="${sha}"
    check_pr "${key}"
    if [ "${command}" = merge ]; then merge_pr; else show_pr; fi
}

# show_pr: what check-pr prints if the PR may be merged.
show_pr() {
    echo "PR #${PR} (${PR_BRANCH}) may be merged at ${PR_SHA}."
    if [ "${PR_OWN}" = yes ]; then echo "Author: ${PR_AUTHOR} (your own account)"; else echo "Author: ${PR_AUTHOR}"; fi
    echo "Merge method: ${PR_METHOD}"
    if [ -n "${PR_GATES}" ]; then
        echo "Gate changes:"
        indented <<<"${PR_GATES}"
    else
        echo "Gate changes: none"
    fi
}

# merge_pr: review and merge what check_pr has just passed.
merge_pr() {
    local text event=APPROVE code=0
    [ "${PR_OWN}" = no ] || event=COMMENT
    text="$(review_text; echo .)" || die "could not write the review."
    text="${text%.}" # it kept the line breaks at the end
    case "${text}" in *"${RUN_KEY}"*) die "the review contains the key of the run. It must not get to GitHub. Nothing was written." ;; esac

    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap '' PIPE # a message that nobody reads must not end the script
    STAGE=open
    if ! post_review "${event}" "${text}"; then
        code=1
    else
        merge_commit || code=2
    fi
    settle_merge "${code}" || exit "$?"
    echo "PR #${PR} (${PR_BRANCH}) is merged at ${PR_SHA}."
}

main() {
    [ "${AGENTIC_WORK_CONTAINER:-}" != 1 ] || die "captain.sh never runs in the container: a Captain works on the host, with the human's own gh login."
    trap on_exit EXIT
    [ "$#" -gt 0 ] || usage_error "no command given."
    local command="$1"
    shift
    case "${command}" in
        register) register_command "$@" ;;
        start) start_command "$@" ;;
        stop) stop_command "$@" ;;
        status) status_command "$@" ;;
        exec | herdr) container_command "${command}" "$@" ;;
        check-pr | merge) pr_command "${command}" "$@" ;;
        help | -h | --help) usage ;;
        *) usage_error "unknown command: ${command}" ;;
    esac
}

{ main "$@"; exit; }
