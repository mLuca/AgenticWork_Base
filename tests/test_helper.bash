# Shared setup for the template's bats suite (tpl-005). Load with `load test_helper` in setup().
# Every test works in its own $BATS_TEST_TMPDIR and never touches the checked-out repository.

# Absolute path of the repository under test (the directory above tests/).
REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
export REPO_ROOT

# Hermetic git: a fixed identity, no user/system config (no signing, hooksPath or includeIf rules
# from /etc/gitconfig leaking in), and a predictable default branch.
export GIT_AUTHOR_NAME="bats" GIT_AUTHOR_EMAIL="bats@example.invalid"
export GIT_COMMITTER_NAME="bats" GIT_COMMITTER_EMAIL="bats@example.invalid"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_TERMINAL_PROMPT=0
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

# git init with `main` as the initial branch, quietly.
git_init() {
    git init -q -b main "$@"
}

# Commit everything in the current repo with the given message.
commit_all() {
    git add -A
    git commit -q -m "$1"
}

# Fail the test with a message (bats prints it).
fail() {
    printf '%s\n' "$@" >&2
    return 1
}

# shellcheck disable=SC2154 # $output is set by bats' `run`
# assert_output_contains <text>: $output (from `run`) contains the literal text.
assert_output_contains() {
    case "${output}" in
        *"$1"*) ;;
        *) fail "expected output to contain: $1" "--- output:" "${output}" ;;
    esac
}

# assert_output_lacks <text>: $output does not contain the literal text.
assert_output_lacks() {
    case "${output}" in
        *"$1"*) fail "expected output NOT to contain: $1" "--- output:" "${output}" ;;
        *) ;;
    esac
}

# teach_reader <agent-config.sh>: let this copy of the reader know the additional key pr.new_key, as a
# later version on main would.
teach_reader() {
    sed -i 's/^\( *\){path: \["pr", "max_open"\],.*/&\n\1{path: ["pr", "new_key"], type: "boolean", default: false},/' "$1"
    grep -q '"new_key"' "$1" || fail "the rules in $1 have changed: adapt teach_reader"
}

# way_out: the commands that the message in $output (or $1) offers after a refused config, to be run as they are.
way_out() {
    sed -n '/^==> Way out: /,$ { s/^    //p }' <<<"${1:-${output}}"
}
