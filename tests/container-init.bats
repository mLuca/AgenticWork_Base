#!/usr/bin/env bats
# base-image/agent-container-init.sh: idempotent runtime wiring of agent configs (ADR-0004, tpl-001).
# Runs against a throwaway HOME and workspace, with a stub `herdr` on PATH.

setup() {
    load test_helper
    INIT="${REPO_ROOT}/base-image/agent-container-init.sh"
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    unset GIT_CONFIG_GLOBAL   # the script writes `git config --global` into this HOME
    WS="${BATS_TEST_TMPDIR}/ws"
    mkdir -p "${WS}"
    STUBS="${BATS_TEST_TMPDIR}/stubs"
    mkdir -p "${STUBS}"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/herdr.log"\n' "${BATS_TEST_TMPDIR}" > "${STUBS}/herdr"
    chmod +x "${STUBS}/herdr"
    export PATH="${STUBS}:${PATH}"
    AGY="${HOME}/.gemini/antigravity-cli/settings.json"
    CODEX="${HOME}/.codex/config.toml"
}

init() {
    bash "${INIT}" "${WS}"
}

MANAGED_DENY='["command(git push --force)","command(git push -f)","command(git push origin main)","command(git push origin master)","command(gh repo delete)","command(gh pr merge)","command(rm -rf /)"]'

@test "adds the workspace to safe.directory exactly once across runs" {
    git_init "${WS}"
    init
    init
    run git config --global --get-all safe.directory
    [ "${status}" -eq 0 ]
    [ "${output}" = "${WS}" ]
}

@test "does not touch safe.directory when the workspace is not a git checkout" {
    init
    run git config --global --get-all safe.directory
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}

@test "seeds agy settings with the managed defaults on first run" {
    init
    [ "$(jq -r .agentMode "${AGY}")" = "auto" ]
    [ "$(jq -r .enableTerminalSandbox "${AGY}")" = "false" ]
    [ "$(jq -c '.permissions.deny' "${AGY}")" = "${MANAGED_DENY}" ]
}

@test "converges new managed deny rules into existing agy settings without overwriting user keys" {
    mkdir -p "$(dirname "${AGY}")"
    cat > "${AGY}" <<'EOF'
{"agentMode": "manual", "theme": "dark",
 "permissions": {"allow": ["command(ls)"], "deny": ["command(curl)", "command(gh pr merge)"]}}
EOF
    init
    init   # idempotent: a second run must not duplicate rules
    [ "$(jq -r .agentMode "${AGY}")" = "manual" ]                 # user scalar wins
    [ "$(jq -r .theme "${AGY}")" = "dark" ]                       # unrelated user key kept
    [ "$(jq -r .enableTerminalSandbox "${AGY}")" = "false" ]      # missing managed scalar added
    [ "$(jq -c .permissions.allow "${AGY}")" = '["command(ls)"]' ]
    [ "$(jq -r '.permissions.deny[0]' "${AGY}")" = "command(curl)" ]  # user rules first, kept
    # every managed rule present exactly once, and nothing else added
    [ "$(jq --argjson m "${MANAGED_DENY}" '[$m[] as $r | [.permissions.deny[] | select(. == $r)] | length == 1] | all' "${AGY}")" = "true" ]
    [ "$(jq '.permissions.deny | length' "${AGY}")" -eq 8 ]
}

@test "backs up invalid agy settings and reseeds them" {
    mkdir -p "$(dirname "${AGY}")"
    printf '{ not json' > "${AGY}"
    run init
    [ "${status}" -eq 0 ]
    assert_output_contains "could not be merged"
    [ "$(jq -r .agentMode "${AGY}")" = "auto" ]
    run bash -c "cat '${AGY}'.invalid-*"
    [ "${output}" = "{ not json" ]
}

@test "treats an empty agy settings file as invalid instead of keeping it empty" {
    mkdir -p "$(dirname "${AGY}")"
    : > "${AGY}"
    init
    [ "$(jq -r .agentMode "${AGY}")" = "auto" ]
    compgen -G "${AGY}.invalid-*" >/dev/null
}

@test "prepends only the missing codex keys, before any table, and keeps user values" {
    mkdir -p "$(dirname "${CODEX}")"
    printf 'approval_policy = "on-request"\n\n[profiles.x]\nsandbox_mode = "read-only"\n' > "${CODEX}"
    init
    init
    [ "$(grep -c '^approval_policy' "${CODEX}")" -eq 1 ]
    grep -qx 'approval_policy = "on-request"' "${CODEX}"
    # sandbox_mode inside [profiles.x] does not count: the top-level key is added before the table.
    [ "$(awk '/^\[/{exit} /^sandbox_mode = "danger-full-access"$/' "${CODEX}" | wc -l)" -eq 1 ]
    grep -qx 'sandbox_mode = "read-only"' "${CODEX}"
}

@test "creates the workspace .claude/skills symlink and replaces a plain-file artifact" {
    mkdir -p "${WS}/.agents/skills" "${WS}/.claude"
    printf '../.agents/skills' > "${WS}/.claude/skills"   # what a Windows checkout leaves behind
    init
    [ -L "${WS}/.claude/skills" ]
    [ "$(readlink "${WS}/.claude/skills")" = "../.agents/skills" ]
    init
    [ "$(readlink "${WS}/.claude/skills")" = "../.agents/skills" ]
}

@test "does not create .claude/skills when the workspace has no .agents/skills" {
    init
    [ ! -e "${WS}/.claude/skills" ]
}

@test "migrates the legacy PROMPT_COMMAND line and adds history persistence once" {
    mkdir -p "${HOME}/.local/share/bash-history"
    printf "export PROMPT_COMMAND='history -a'\n" > "${HOME}/.bashrc"
    init
    init
    run grep -Fxc "export PROMPT_COMMAND='history -a'" "${HOME}/.bashrc"
    [ "${output}" = "0" ]   # legacy overwriting line is gone
    [ "$(grep -c 'HISTFILE=.*/bash-history' "${HOME}/.bashrc")" -eq 1 ]
    [ "$(grep -c 'export PROMPT_COMMAND="history -a' "${HOME}/.bashrc")" -eq 2 ]   # migrated + new block
}

@test "the written PROMPT_COMMAND line chains an existing hook and is idempotent" {
    mkdir -p "${HOME}/.local/share/bash-history"
    init
    run bash -c '
        PROMPT_COMMAND="vscode_hook"
        line="$(grep "export PROMPT_COMMAND=" "$HOME/.bashrc" | tail -n 1)"
        eval "$line"; eval "$line"
        printf "%s" "$PROMPT_COMMAND"'
    [ "${output}" = "history -a; vscode_hook" ]
}

@test "installs the three Herdr integrations" {
    init
    run cat "${BATS_TEST_TMPDIR}/herdr.log"
    assert_output_contains "integration install antigravity-cli"
    assert_output_contains "integration install claude"
    assert_output_contains "integration install codex"
}
