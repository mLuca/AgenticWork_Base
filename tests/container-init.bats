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
    # A fixture skill source, so the $HOME skill links are exercised on any runner (CI has no
    # /opt/agent-skills) and never depend on the image's contents.
    export AGENT_SKILLS_DIR="${BATS_TEST_TMPDIR}/agent-skills"
    mkdir -p "${AGENT_SKILLS_DIR}/demo-skill"
    AGY="${HOME}/.gemini/antigravity-cli/settings.json"
    CODEX="${HOME}/.codex/config.toml"
}

init() {
    bash "${INIT}" "${WS}"
}

MANAGED_DENY='["command(git push --force)","command(git push -f)","command(git push origin main)","command(git push origin master)","command(gh repo delete)","command(gh pr merge)","command(rm -rf /)","command(cat .env)","command(cat ./.env)","read_file(.env)"]'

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

# use_system_safe_dirs <value>...: point git's system config at a temp file holding these
# safe.directory values (tpl-015), so the tests never read or write the real /etc/gitconfig.
use_system_safe_dirs() {
    export GIT_CONFIG_SYSTEM="${BATS_TEST_TMPDIR}/system-gitconfig"
    unset GIT_CONFIG_NOSYSTEM
    : > "${GIT_CONFIG_SYSTEM}"
    local v
    for v in "$@"; do
        git config --file "${GIT_CONFIG_SYSTEM}" --add safe.directory "${v}"
    done
}

@test "adds no global safe.directory when a system entry names the workspace exactly" {
    git_init "${WS}"
    use_system_safe_dirs "${WS}"
    init
    init
    run git config --global --get-all safe.directory
    [ "${status}" -ne 0 ] || fail "global entry added: ${output}"
    [ "$(git config --system --get-all safe.directory)" = "${WS}" ] || fail "system file changed"
}

@test "adds no global safe.directory when a system '/*' entry covers the workspace as a prefix" {
    WS="${BATS_TEST_TMPDIR}/workspaces/proj/.worktrees/wt"   # nested, like a task worktree
    mkdir -p "${WS}"
    git_init "${WS}"
    use_system_safe_dirs "/somewhere/else" "${BATS_TEST_TMPDIR}/workspaces/*"
    init
    run git config --global --get-all safe.directory
    [ "${status}" -ne 0 ] || fail "global entry added: ${output}"
}

@test "still adds the global safe.directory once when no system entry covers the workspace" {
    git_init "${WS}"
    use_system_safe_dirs "${WS}-other" "${WS}/sub/*"
    init
    init
    [ "$(git config --global --get-all safe.directory)" = "${WS}" ]
}

@test "a '/*' system entry does not cover a sibling path that only shares its prefix" {
    WS="${BATS_TEST_TMPDIR}/workspaces-other/proj"
    mkdir -p "${WS}"
    git_init "${WS}"
    use_system_safe_dirs "${BATS_TEST_TMPDIR}/workspaces/*"
    init
    [ "$(git config --global --get-all safe.directory)" = "${WS}" ]
}

@test "a '/*' system entry does not cover its own parent directory" {
    WS="${BATS_TEST_TMPDIR}/workspaces"
    mkdir -p "${WS}"
    git_init "${WS}"
    use_system_safe_dirs "${BATS_TEST_TMPDIR}/workspaces/*"
    init
    [ "$(git config --global --get-all safe.directory)" = "${WS}" ]
}

@test "ignores system entries under GIT_CONFIG_NOSYSTEM, as git does, and still adds the global one" {
    git_init "${WS}"
    use_system_safe_dirs "*"
    export GIT_CONFIG_NOSYSTEM=1   # git skips the system file, so only the global entry can help
    init
    [ "$(git config --global --get-all safe.directory)" = "${WS}" ]
}

@test "a bare '*' system entry covers every workspace, as it does for git" {
    git_init "${WS}"
    use_system_safe_dirs "*"
    init
    run git config --global --get-all safe.directory
    [ "${status}" -ne 0 ] || fail "global entry added: ${output}"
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
    [ "$(jq '.permissions.deny | length' "${AGY}")" -eq 11 ]
}

@test "adds the .env deny rules once to the settings an older image wrote, after the user's own rules" {
    mkdir -p "$(dirname "${AGY}")"
    # 0.2.4's managed rules, one of the new rules already added by the user, and a rule of their own.
    jq -n --argjson m "${MANAGED_DENY}" \
        '{permissions: {deny: (["read_file(.env)", "command(curl)"] + ($m | map(select(contains(".env") | not))))}}' > "${AGY}"
    init
    init
    run jq -c '[.permissions.deny[] | select(contains(".env"))]' "${AGY}"
    [ "${output}" = '["read_file(.env)","command(cat .env)","command(cat ./.env)"]' ] || fail "${output}"
    [ "$(jq -c '.permissions.deny[:2]' "${AGY}")" = '["read_file(.env)","command(curl)"]' ]
    # .env.example documents the token tiers and must stay readable.
    run jq -e '[.permissions.deny[] | select(contains(".env.example") or contains(".env*"))] | length == 0' "${AGY}"
    [ "${status}" -eq 0 ] || fail "a rule covers .env.example"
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

# fail_under <cmd> <path-prefix>: shadow <cmd> on PATH so it fails like a symlink-less bind mount
# (tpl-011) whenever its last argument (the destination) is under <path-prefix>, and runs the real
# command otherwise. Every call's destination is logged to $BATS_TEST_TMPDIR/<cmd>.log.
fail_under() {
    local cmd="$1" prefix="$2" real
    real="$(command -v "${cmd}")"
    : > "${BATS_TEST_TMPDIR}/${cmd}.log"   # exists even if the command is never called
    cat > "${STUBS}/${cmd}" <<EOF
#!/usr/bin/env bash
dest="\${!#}"
printf '%s\n' "\${dest}" >> "${BATS_TEST_TMPDIR}/${cmd}.log"
case "\${dest}" in
    "${prefix}"*) echo "${cmd}: failed to create symbolic link '\${dest}': Permission denied" >&2; exit 1 ;;
esac
exec "${real}" "\$@"
EOF
    chmod +x "${STUBS}/${cmd}"
}

# The files in .claude/ other than settings.json, sorted: catches leftover staging links.
claude_dir_entries() {
    find "${WS}/.claude" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tr '\n' ' '
}

# The $HOME skill links point at the fixture skill in all three agent skill folders.
assert_home_skill_links() {
    local d
    for d in .agents/skills .claude/skills .gemini/config/skills; do
        [ "$(readlink "${HOME}/${d}/demo-skill")" = "${AGENT_SKILLS_DIR}/demo-skill" ] \
            || fail "HOME skill link ~/${d}/demo-skill missing or wrong"
    done
}

@test "a workspace that cannot hold symlinks: warns, keeps the artifact and finishes the script" {
    git_init "${WS}"
    mkdir -p "${WS}/.agents/skills" "${WS}/.claude"
    printf '../.agents/skills' > "${WS}/.claude/skills"   # what a Windows checkout leaves behind
    fail_under ln "${WS}/"
    run init
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "WARNING"
    [ -f "${WS}/.claude/skills" ] && [ ! -L "${WS}/.claude/skills" ] || fail "artifact was replaced or removed"
    [ "$(cat "${WS}/.claude/skills")" = "../.agents/skills" ]
    [ "$(claude_dir_entries)" = "skills " ] || fail "leftovers in .claude/: $(claude_dir_entries)"
    assert_home_skill_links
    # Later steps still ran: the workspace is registered as a safe.directory.
    [ "$(git config --global --get-all safe.directory)" = "${WS}" ]
}

@test "the symlink warning names the link, the cause, the impact and the remedy" {
    mkdir -p "${WS}/.agents/skills"
    fail_under ln "${WS}/"
    run init
    [ "${status}" -eq 0 ]
    assert_output_contains ".claude/skills -> ../.agents/skills"
    assert_output_contains "does not allow symlinks"
    assert_output_contains "Developer Mode"
    assert_output_contains "Claude Code"
    assert_output_contains "WSL2"
    assert_output_contains "bash .devcontainer/post-create.sh"
    [ ! -e "${WS}/.claude/skills" ]
    [ -z "$(claude_dir_entries)" ] || fail "leftovers in .claude/: $(claude_dir_entries)"
}

@test "a failure after the staging link still warns, keeps the artifact and leaves nothing behind" {
    mkdir -p "${WS}/.agents/skills" "${WS}/.claude"
    printf '../.agents/skills' > "${WS}/.claude/skills"
    fail_under mv "${WS}/"
    run init
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "WARNING"
    [ -f "${WS}/.claude/skills" ] && [ ! -L "${WS}/.claude/skills" ] || fail "artifact was replaced or removed"
    [ "$(claude_dir_entries)" = "skills " ] || fail "leftovers in .claude/: $(claude_dir_entries)"
}

@test "an already-correct .claude/skills link is left alone (no probe, no relink)" {
    mkdir -p "${WS}/.agents/skills" "${WS}/.claude"
    ln -s ../.agents/skills "${WS}/.claude/skills"
    fail_under ln "${WS}/"   # any attempt to link inside the workspace would fail and warn
    run init
    [ "${status}" -eq 0 ]
    assert_output_lacks "WARNING"
    [ "$(readlink "${WS}/.claude/skills")" = "../.agents/skills" ]
    run grep -c "^${WS}/" "${BATS_TEST_TMPDIR}/ln.log"
    [ "${output}" = "0" ] || fail "ln was called for the workspace"
}

@test "replaces a link that points elsewhere and leaves no staging link behind" {
    mkdir -p "${WS}/.agents/skills" "${WS}/.claude"
    ln -s /somewhere/else "${WS}/.claude/skills"
    run init
    [ "${status}" -eq 0 ]
    assert_output_lacks "WARNING"
    [ "$(readlink "${WS}/.claude/skills")" = "../.agents/skills" ]
    [ "$(claude_dir_entries)" = "skills " ] || fail "leftovers in .claude/: $(claude_dir_entries)"
    assert_home_skill_links
}

@test "replaces a directory artifact once the link can be created, but keeps it when it cannot" {
    mkdir -p "${WS}/.agents/skills" "${WS}/.claude/skills/old"
    fail_under ln "${WS}/"
    run init
    [ "${status}" -eq 0 ]
    [ -d "${WS}/.claude/skills/old" ] || fail "directory artifact removed although no link could be made"
    rm -f "${STUBS}/ln"
    run init
    [ "${status}" -eq 0 ]
    [ "$(readlink "${WS}/.claude/skills")" = "../.agents/skills" ]
    [ "$(claude_dir_entries)" = "skills " ] || fail "leftovers in .claude/: $(claude_dir_entries)"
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
