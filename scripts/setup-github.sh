#!/usr/bin/env bash
# Per-project GitHub setup (spec 0001 §4.9; ADR-0012 Decision 3): applies the tracked rulesets of
# .github/rulesets/, enables automatic deletion of merged branches, and explains the agents' token
# for the github.tier and github.merge_gate that .agenticwork.json declares (spec 0002 §4.4; spec 0003
# §4.2 to §4.4; ADR-0013, ADR-0014).
#
#   bash scripts/setup-github.sh [--dry-run] [--yes]     (or: just setup-github [--dry-run] [--yes])
#
# --yes confirms deleting the ruleset "Human approval for main" when the merge gate is `human` again.
# Without it the ruleset is only named. No other ruleset is ever deleted.
#
# The human runs it on the host with their own `gh` login, which needs admin rights. It uses only bash
# (3.2 is enough), git and gh, so Git Bash on Windows works, and it never reads or stores a token.
# Running it again converges. Exit codes: 0 done, 1 error, 3 this plan has no rulesets (no Tier 2).
set -euo pipefail

# <file>|<ruleset name>|<target>|<bypass>. tests/setup-github.bats checks it against the files. The
# bypass is `none`, or the mode in which the repository admin role may bypass the ruleset. It covers a
# whole ruleset, so creating tags is separate from the rules that make published tags permanent.
# approval-* applies only with the merge gate `approval`. The template-* ones apply only while
# .agentic-template exists, and `just init-project` deletes them.
APPROVAL_RULESET="Human approval for main"
RULESETS='
.github/rulesets/main.json|PRs for main|branch|none
.github/rulesets/approval-main.json|Human approval for main|branch|pull_request
.github/rulesets/template-main.json|Template checks for main|branch|none
.github/rulesets/template-base-image-tags.json|Base image tags|tag|none
.github/rulesets/template-release-tags.json|Release tags|tag|none
.github/rulesets/template-tag-creation.json|Tag creation|tag|always
'

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

DRY_RUN=0 YES=0
for arg in "$@"; do
    case "${arg}" in
        --dry-run) DRY_RUN=1 ;;
        --yes) YES=1 ;;
        *) die "usage: setup-github.sh [--dry-run] [--yes]" ;;
    esac
done

[ "${AGENTIC_WORK_CONTAINER:-}" != 1 ] || die "run this on the host, with your own gh login (it needs admin rights). Your admin login must not enter the container, and the agents' token has no Administration permission."
command -v gh >/dev/null 2>&1 || die "gh not found. Install the GitHub CLI: https://cli.github.com"
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# --- declared tier and merge gate ------------------------------------------------

# Read from this checkout and not from main, because the human runs it here on purpose. The host may
# have no jq, so this doesn't use agent-config.sh; the gate has already validated the file's JSON.
CONFIG_FILE=.agenticwork.json
CONFIG=""
NEWLINE=$'\n'
if [ -e "${CONFIG_FILE}" ]; then
    CONFIG="$(cat "${CONFIG_FILE}")" || die "${CONFIG_FILE} could not be read. Nothing was changed."
    # grep works by line, but JSON may break the line between a key and its value.
    CONFIG="${CONFIG//${NEWLINE}/ }"
fi

# config_value <key> <default>: print the raw JSON value of a key of the "github" section. The schema
# has each of these names only once. The colon belongs to the pattern: a gate path can be called "tier".
config_value() {
    local found value='("[^"]*"|[^],}"[:space:]]+)'
    found="$(grep -oE "\"$1\"[[:space:]]*:[[:space:]]*${value}?" <<<"${CONFIG}")" || [ "$?" -eq 1 ] \
        || die "${CONFIG_FILE}: could not look for github.$1. Nothing was changed."
    case "${found}" in
        "") printf '%s\n' "$2"; return ;;
        *"${NEWLINE}"*) die "${CONFIG_FILE}: github.$1 is there more than once. Nothing was changed." ;;
    esac
    found="${found#*:}"
    printf '%s\n' "${found#"${found%%[![:space:]]*}"}"
}

TIER="$(config_value tier 2)" || exit 1
MERGE_GATE="$(config_value merge_gate '"human"')" || exit 1
case "${TIER}" in
    0 | 1 | 2) ;;
    *) die "${CONFIG_FILE}: github.tier must be 0, 1 or 2, not '${TIER}'. Nothing was changed." ;;
esac
case "${MERGE_GATE}" in
    '"human"') MERGE_GATE=human ;;
    '"approval"') MERGE_GATE=approval ;;
    *) die "${CONFIG_FILE}: github.merge_gate must be \"human\" or \"approval\", not '${MERGE_GATE}'. Nothing was changed." ;;
esac

# --- GitHub API ------------------------------------------------------------------

ERR_FILE="$(mktemp)"
trap 'rm -f "${ERR_FILE}"' EXIT

# api <gh api arguments>: set OUT to the answer; on failure set ERR to gh's message and return 1.
OUT="" ERR=""
api() {
    ERR=""
    OUT="$(gh api "$@" 2>"${ERR_FILE}")" || {
        ERR="$(cat "${ERR_FILE}")"
        return 1
    }
}

# Private repositories on GitHub Free answer 403 to ruleset calls. A login or token without the
# permission, or a rate limit, answers 403 as well and must not look like a missing feature.
plan_has_no_rulesets() {
    [ "${PRIVATE}" = true ] || return 1
    case "${ERR}" in
        *"not accessible"* | *"rate limit"*) return 1 ;;
        *"HTTP 403"*) return 0 ;;
    esac
    return 1
}

api_failed() {
    case "${ERR}" in
        *"not accessible"*) die "$1: ${ERR}
gh uses a token without the Administration permission. Use your own login: unset GH_TOKEN and GITHUB_TOKEN, then run gh auth login." ;;
    esac
    die "$1: ${ERR}"
}

# --- who and where ---------------------------------------------------------------

api user --jq .login || die "gh has no working login: ${ERR}
Run: gh auth login"
LOGIN="${OUT}"
# One word each; an empty role (no access) is printed as NONE.
repo_info="$(gh repo view --json nameWithOwner,viewerPermission,isPrivate,deleteBranchOnMerge \
    --jq '[.nameWithOwner, (.viewerPermission | if . == null or . == "" then "NONE" else . end), .isPrivate, .deleteBranchOnMerge] | map(tostring) | join(" ")')" \
    || die "gh could not find the GitHub repository of this checkout."
read -r REPO ROLE PRIVATE DELETE_ON_MERGE <<<"${repo_info}"
[ "${ROLE}" = ADMIN ] || die "${LOGIN} has the role ${ROLE} on ${REPO}, but this needs admin rights. Nothing was changed."
info "Setting up ${REPO} as ${LOGIN}$([ "${DRY_RUN}" -eq 0 ] || echo " (dry run: nothing is changed)")"
info "Applying github.tier ${TIER}, github.merge_gate ${MERGE_GATE} (from ${CONFIG_FILE}, or the defaults)"

# The rulesets that apply here. All files must exist before anything is written.
selected=""
while IFS='|' read -r file name target bypass; do
    [ -n "${file}" ] || continue
    case "${file}" in
        */template-*) [ -f .agentic-template ] || continue ;;
        */approval-*) [ "${MERGE_GATE}" = approval ] || continue ;;
    esac
    [ -f "${file}" ] || die "${file} is missing. Nothing was changed."
    selected="${selected}${file}|${name}|${target}|${bypass}
"
done <<<"${RULESETS}"

# --- rulesets --------------------------------------------------------------------

REQUIRED_CHECKS=""
# Add the check names that ruleset <id> requires on the server to REQUIRED_CHECKS.
collect_required_checks() {
    api "repos/${REPO}/rulesets/$1" \
        --jq '.rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' \
        || api_failed "could not read ruleset $1"
    REQUIRED_CHECKS="${REQUIRED_CHECKS}${OUT}
"
}

# Print the id of the repository's ruleset with this name and target, given the list; empty if none.
find_ruleset() {
    local id target name
    while read -r id target name; do
        if [ "${name}" = "$2" ] && [ "${target}" = "$3" ]; then
            printf '%s\n' "${id}"
            return 0
        fi
    done <<<"$1"
}

# plan_ruleset <file> <name> <id or empty>: the dry run of apply_ruleset.
plan_ruleset() {
    if [ -n "$3" ]; then
        info "would apply '$2' (replace ruleset $3)"
        # One rule per line. Only the fields that the files set.
        api "repos/${REPO}/rulesets/$3" --jq '{name, target, enforcement, bypass_actors, conditions}, .rules[]?' \
            || api_failed "could not read ruleset $3"
        printf -- '--- on GitHub now:\n%s\n' "${OUT}"
        collect_required_checks "$3"
    else
        info "would create '$2'"
    fi
    printf -- '--- %s:\n%s\n' "$1" "$(cat "$1")"
}

# apply_ruleset <file> <name> <id or empty> <bypass>: create or replace it, then verify what GitHub
# stored: it must be active and have exactly the expected bypass actors. Returns 1 if the plan has no
# rulesets.
apply_ruleset() {
    local id="$3" done_word=applied actors="[]" bypass="no bypass actors"
    if [ "$4" != none ]; then
        actors='[{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "'"$4"'"}]' # 5 is admin
        bypass="bypass actors: only the admin role, mode $4"
    fi
    if [ -n "${id}" ]; then
        api --method PUT "repos/${REPO}/rulesets/${id}" --input "$1" --jq .id
    else
        done_word=created
        api --method POST "repos/${REPO}/rulesets" --input "$1" --jq .id
    fi || {
        plan_has_no_rulesets && return 1
        api_failed "could not write ruleset '$2'"
    }
    id="${OUT}"
    # GitHub may add fields to an actor. It leaves out the whole list for a login without write access.
    api "repos/${REPO}/rulesets/${id}" --jq '.enforcement == "active" and (.bypass_actors
        | type == "array" and map({actor_id, actor_type, bypass_mode}) == '"${actors}"')' \
        || api_failed "could not read back ruleset '$2'"
    [ "${OUT}" = true ] || die "ruleset '$2' is not as expected (active, ${bypass}). Check https://github.com/${REPO}/rules/${id}"
    info "${done_word} '$2' (ruleset ${id}, active, ${bypass})"
    collect_required_checks "${id}"
}

# After a change back to `human`: name the approval ruleset <id>, and delete it only with --yes.
retire_approval_ruleset() {
    local found="'${APPROVAL_RULESET}' (ruleset $1)"
    if [ "${YES}" -eq 0 ]; then
        warn "${found} exists, but github.merge_gate is human. It stays, so GitHub still requires an approval on main. To delete it, run this again with --yes."
    elif [ "${DRY_RUN}" -eq 1 ]; then
        info "would delete ${found}, because github.merge_gate is human"
    else
        api --method DELETE "repos/${REPO}/rulesets/$1" || api_failed "could not delete ${found}"
        info "deleted ${found}, because github.merge_gate is human"
    fi
}

HAS_RULESETS=1
# Without includes_parents=false the list has the organization's rulesets too.
if api --paginate "repos/${REPO}/rulesets?includes_parents=false&per_page=100" --jq '.[] | "\(.id) \(.target) \(.name)"'; then
    existing="${OUT}"
    while IFS='|' read -r file name target bypass; do
        [ -n "${file}" ] || continue
        id="$(find_ruleset "${existing}" "${name}" "${target}")"
        if [ "${DRY_RUN}" -eq 1 ]; then
            plan_ruleset "${file}" "${name}" "${id}"
        elif ! apply_ruleset "${file}" "${name}" "${id}" "${bypass}"; then
            HAS_RULESETS=0
            break
        fi
    done <<<"${selected}"
    if [ "${MERGE_GATE}" = human ] && [ "${HAS_RULESETS}" -eq 1 ]; then
        id="$(find_ruleset "${existing}" "${APPROVAL_RULESET}" branch)"
        [ -z "${id}" ] || retire_approval_ruleset "${id}"
    fi
elif plan_has_no_rulesets; then
    HAS_RULESETS=0
else
    api_failed "could not list the rulesets"
fi
plan_message="${ERR}"

# --- repository setting ----------------------------------------------------------

if [ "${DELETE_ON_MERGE}" = true ]; then
    info "delete_branch_on_merge is already enabled"
elif [ "${DRY_RUN}" -eq 1 ]; then
    info "would enable delete_branch_on_merge"
else
    api --method PATCH "repos/${REPO}" -F delete_branch_on_merge=true --jq .delete_branch_on_merge || api_failed "could not enable delete_branch_on_merge"
    [ "${OUT}" = true ] || die "delete_branch_on_merge is still off."
    info "enabled delete_branch_on_merge"
fi

# --- token instructions ----------------------------------------------------------

# Only those of the declared tier. Tiers 0 and 1 never describe a token that can write.
# In tier 2 the merge gate decides whose token it is.
token_instructions() {
    local scope=public_repo
    [ "${PRIVATE}" != true ] || scope=repo
    case "${TIER}:${MERGE_GATE}" in
        0:*) cat <<EOF2 ;;

Next: nothing. This project declares github.tier 0, so put no token into .env, and remove one that is there.
The agents commit locally; you push, open PRs and merge from the host (see .env.example).
EOF2
        1:*) cat <<EOF2 ;;

Next: the agents' read-only token. This project declares github.tier 1: the agents may look at PRs and CI,
and you push, open PRs and merge from the host. GitHub creates fine-grained tokens only in the browser, so
this step is yours. Skip it if .env already has a valid one.

  1. Open https://github.com/settings/personal-access-tokens/new
  2. Expiration: at most 90 days
  3. Repository access: "Only select repositories", and there only ${REPO}
  4. Repository permissions:
       Metadata         Read
       Contents         Read
       Pull requests    Read
       Actions          Read
     Leave everything else at "No access".
  5. Put it into .env in the main checkout (gitignored, never commit it) as the line
       GH_TOKEN=<the token>
     Leave the --env-file line in .devcontainer/devcontainer.json commented out: only the just recipes read it.
EOF2
        2:approval) cat <<EOF2 ;;

Next: the agents' token. This project declares github.merge_gate approval, so the token belongs to a machine
user: a second GitHub account that you control and only the agents use. Skip what is already done.

  1. Give the machine user write access to ${REPO}, never admin, at
     https://github.com/${REPO}/settings/access and accept the invitation as that account.
     Invite it only to projects run with agents: its token reaches every repository that it can write to.
  2. Signed in as the machine user, open https://github.com/settings/tokens/new (a classic token, because
     fine-grained ones don't cover the repositories of another personal account)
  3. Expiration: at most 90 days. GitHub also offers no expiration: don't choose that.
  4. Scopes: only ${scope}. Never workflow, admin:* or delete_repo.
  5. Put it into .env in the main checkout (gitignored, never commit it) as the line
       GH_TOKEN=<the token>
     Leave the --env-file line in .devcontainer/devcontainer.json commented out: only the just recipes read it.

Merging to main with this gate:
  - an agent's PR: approve it, then merge it. A push after your approval needs a new one.
  - your own PR: merge it through the bypass for admins. The required checks still apply.
EOF2
        2:human) cat <<EOF2 ;;

Next: the agents' token. GitHub creates fine-grained tokens only in the browser, so this step is yours.
Skip it if .env already has a valid one.

  1. Open https://github.com/settings/personal-access-tokens/new
  2. Expiration: at most 90 days
  3. Repository access: "Only select repositories", and there only ${REPO}
  4. Repository permissions:
       Metadata         Read
       Contents         Read and write
       Pull requests    Read and write
       Actions          Read
     Leave everything else at "No access", above all Workflows and Administration.
  5. Put it into .env in the main checkout (gitignored, never commit it) as the line
       GH_TOKEN=<the token>
     Leave the --env-file line in .devcontainer/devcontainer.json commented out: only the just recipes read it.
EOF2
    esac
}

if [ "${HAS_RULESETS}" -eq 0 ]; then
    cat <<EOF2

GitHub refused the rulesets: ${plan_message}

EOF2
    if [ "${TIER}" -eq 2 ]; then
        cat <<EOF2
Rulesets need a public repository or a paid plan. Without them nothing on GitHub protects main, so this
project stays on Tier 0: give the agents no token, and push and open PRs yourself (see .env.example).
EOF2
    else
        cat <<EOF2
Rulesets need a public repository or a paid plan. Without them nothing on GitHub protects main. The declared
github.tier ${TIER} works without them, because the agents don't push.
EOF2
        token_instructions
    fi
    exit 3
fi

# --- required checks that never ran ----------------------------------------------

# A typo in a required check name would block every PR.
if api --paginate "repos/${REPO}/commits/main/check-runs?per_page=100" --jq '.check_runs[].name'; then
    reported="${OUT}"
    while IFS= read -r check; do
        [ -n "${check}" ] || continue
        grep -Fxq -- "${check}" <<<"${reported}" \
            || warn "required check '${check}' has not reported on main's latest commit. If no workflow job has exactly this name, every PR is blocked."
    done <<<"$(sort -u <<<"${REQUIRED_CHECKS}")"
else
    warn "could not read the checks of main's latest commit, so the required check names are not verified: ${ERR}"
fi

token_instructions
