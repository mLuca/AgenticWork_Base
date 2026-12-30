# Reusable `gh` stub for the agent-recipe tests (spec 0001). Load it after test_helper:
#
#     load test_helper
#     load stub-gh
#     stub_gh_setup
#     stub_gh_respond 'api *rules/branches/main' "${RULES_JSON}"
#
# Nothing here reaches GitHub: the stub is first on PATH, a call without a canned response fails
# loudly, and git is limited to local repositories. Test files add responses with
# stub_gh_respond, so they never need to edit this file.
#
#   $STUB_GH_LOG     one line per call: `token=set|unset <arguments>` (newlines written as \n)
#   $STUB_GIT_LOG    the same for `git push`, plus the prompt settings (after stub_git_push_setup)

# Create the stub in $BATS_TEST_TMPDIR and put it first on PATH.
stub_gh_setup() {
    STUB_GH_DIR="${BATS_TEST_TMPDIR}/stub-gh"
    STUB_GH_LOG="${STUB_GH_DIR}/calls.log"
    export STUB_GH_DIR STUB_GH_LOG
    mkdir -p "${STUB_GH_DIR}/bin" "${STUB_GH_DIR}/responses"
    : > "${STUB_GH_LOG}"
    cat > "${STUB_GH_DIR}/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
printf 'token=%s %s\n' "$([ -n "${GH_TOKEN:-}" ] && echo set || echo unset)" "${args//$'\n'/\\n}" >> "${STUB_GH_LOG}"
# Built in: the credential helper answers with the token it was given, like the real gh.
if [ "${1:-} ${2:-}" = "auth git-credential" ]; then
    cat > /dev/null
    if [ "${3:-}" = get ] && [ -n "${GH_TOKEN:-}" ]; then
        printf 'username=x-access-token\npassword=%s\n' "${GH_TOKEN}"
    fi
    exit 0
fi
for r in "${STUB_GH_DIR}"/responses/*/; do
    [ -d "${r}" ] || continue
    pattern="$(cat "${r}pattern")"
    # shellcheck disable=SC2053 # the pattern is a glob on purpose
    [[ "${args}" == ${pattern} ]] || continue
    cat "${r}stdout"
    cat "${r}stderr" >&2
    rc="$(cat "${r}rc")"
    [ ! -e "${r}once" ] || rm -rf "${r}"
    exit "${rc}"
done
echo "stub gh: no canned response for: ${args}" >&2
exit 99
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"
    export PATH="${STUB_GH_DIR}/bin:${PATH}"
    # Real git may only use local repositories: a push that misses the wrapper fails, never connects.
    export GIT_ALLOW_PROTOCOL=file
}

# stub_gh_respond [--once] [--rc N] [--stderr TEXT] <pattern> [stdout]
# Answer calls whose space-joined arguments match the glob <pattern>. The first match in the order of
# registration wins; a `--once` response is used up by one call, so a sequence of them (for example
# pending, pending, green) can end with a permanent one. stub_gh_reset drops all responses.
stub_gh_respond() {
    local once=0 rc=0 stderr="" n dir
    while :; do
        case "$1" in
            --once) once=1; shift ;;
            --rc) rc="$2"; shift 2 ;;
            --stderr) stderr="$2"$'\n'; shift 2 ;;
            *) break ;;
        esac
    done
    n="$(($(cat "${STUB_GH_DIR}/counter" 2>/dev/null || echo 0) + 1))"
    echo "${n}" > "${STUB_GH_DIR}/counter"
    dir="${STUB_GH_DIR}/responses/$(printf '%04d' "${n}")"
    mkdir -p "${dir}"
    printf '%s' "$1" > "${dir}/pattern"
    printf '%s' "${2:-}" > "${dir}/stdout"
    printf '%s' "${stderr}" > "${dir}/stderr"
    printf '%s' "${rc}" > "${dir}/rc"
    [ "${once}" -eq 0 ] || touch "${dir}/once"
}

stub_gh_reset() { rm -rf "${STUB_GH_DIR}"/responses/*; }

# stub_git_push_setup <bare repo>: let `git push` to a https://github.com origin land in a local bare
# repository, so tests push for real without a network. Every other git command is untouched.
# Each push is logged to $STUB_GIT_LOG, and $STUB_GIT_CREDENTIAL holds what Git's credential helpers
# would have sent to github.com for it.
stub_git_push_setup() {
    STUB_GIT_REAL="$(command -v git)"
    STUB_GIT_BARE="$1"
    STUB_GIT_LOG="${STUB_GH_DIR}/git-push.log"
    STUB_GIT_CREDENTIAL="${STUB_GH_DIR}/git-credential.log"
    STUB_GIT_REJECT="${STUB_GH_DIR}/git-push.reject"
    export STUB_GIT_REAL STUB_GIT_BARE STUB_GIT_LOG STUB_GIT_CREDENTIAL STUB_GIT_REJECT
    : > "${STUB_GIT_LOG}"
    cat > "${STUB_GH_DIR}/bin/git" <<'STUB'
#!/usr/bin/env bash
# Global options come before the subcommand; -c and -C take a separate value.
n=1
while [[ "${!n:-}" == -* ]]; do
    case "${!n}" in -c | -C) n=$((n + 2)) ;; *) n=$((n + 1)) ;; esac
done
[ "${!n:-}" = push ] || exec "${STUB_GIT_REAL}" "$@"
opts=("${@:1:n-1}")
printf 'token=%s prompt=%s askpass=%s %s\n' "$([ -n "${GH_TOKEN:-}" ] && echo set || echo unset)" \
    "${GIT_TERMINAL_PROMPT-unset}" "${GIT_ASKPASS-unset}" "$*" >> "${STUB_GIT_LOG}"
printf 'protocol=https\nhost=github.com\n\n' \
    | "${STUB_GIT_REAL}" "${opts[@]}" credential fill > "${STUB_GIT_CREDENTIAL}" 2>&1
if [ -e "${STUB_GIT_REJECT}" ]; then
    cat "${STUB_GIT_REJECT}" >&2
    exit 1
fi
url="$("${STUB_GIT_REAL}" config --get remote.origin.url)"
exec "${STUB_GIT_REAL}" -c "url.${STUB_GIT_BARE}.insteadOf=${url}" "$@"
STUB
    chmod +x "${STUB_GH_DIR}/bin/git"
    hash -r # the test's shell may have cached the path of the real git
}

# stub_git_push_reject <text>: every following push fails with this output.
stub_git_push_reject() { printf '%s\n' "$1" > "${STUB_GIT_REJECT}"; }

# stub_git_fetch_setup: after stub_git_push_setup, let `git fetch` read the same bare repository, like a public origin.
stub_git_fetch_setup() {
    # shellcheck disable=SC2016 # for the stub
    sed -i 's|^\[ "${!n:-}" = push \]|[ "${!n:-}" != fetch ] \|\| exec "${STUB_GIT_REAL}" -c "url.${STUB_GIT_BARE}.insteadOf=$("${STUB_GIT_REAL}" config --get remote.origin.url)" "$@"\n&|' "${STUB_GH_DIR}/bin/git"
    grep -q '!= fetch' "${STUB_GH_DIR}/bin/git" || fail "the git stub has changed: adapt stub_git_fetch_setup"
}
