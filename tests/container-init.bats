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
    # The agy rules that the image installs, read from the repository instead of the image path.
    export AGY_RULES_FILE="${REPO_ROOT}/base-image/guards/agy-permissions.json"
    AGY="${HOME}/.gemini/antigravity-cli/settings.json"
    CODEX="${HOME}/.codex/config.toml"
}

init() {
    bash "${INIT}" "${WS}"
}

# managed_deny: the managed agy rules with the workspace path filled in, as a JSON array.
managed_deny() {
    jq -c --arg ws "${WS}" '[.permissions.deny[] | split("@WORKSPACE_DIR@") | join($ws)]' "${AGY_RULES_FILE}"
}

# The managed rules of image 0.2.5. They stay in the settings of existing volumes.
OLD_DENY='["command(git push --force)","command(git push -f)","command(git push origin main)","command(git push origin master)","command(gh repo delete)","command(gh pr merge)","command(rm -rf /)","command(cat .env)","command(cat ./.env)","read_file(.env)"]'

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
    [ "$(jq -c '.permissions.deny' "${AGY}")" = "$(managed_deny)" ] || fail "$(cat "${AGY}")"
    for rule in "command(gh)" "command(git push)" "read_file(${WS}/.env)" "command(cat ${WS}/.env)"; do
        jq -e --arg r "${rule}" '.permissions.deny | index($r)' "${AGY}" >/dev/null || fail "missing rule: ${rule}"
    done
    run cat "${AGY}"
    assert_output_lacks "@WORKSPACE_DIR@"
}

@test "agy rules hold the absolute workspace path, also for a relative argument or an unusual name" {
    WS="${BATS_TEST_TMPDIR}/a & b \\1"
    mkdir -p "${WS}"
    init
    [ "$(jq -c '.permissions.deny' "${AGY}")" = "$(managed_deny)" ] || fail "$(cat "${AGY}")"
    rm "${AGY}"
    cd "${WS}"
    bash "${INIT}" ./
    [ "$(jq -c '.permissions.deny' "${AGY}")" = "$(managed_deny)" ] || fail "$(cat "${AGY}")"
}

@test "a missing, invalid or empty agy rules file stops the init script and leaves the agy settings alone" {
    export AGY_RULES_FILE="${BATS_TEST_TMPDIR}/rules.json"
    run init
    [ "${status}" -ne 0 ] || fail "accepted a missing rules file"
    assert_output_contains "ERROR"
    assert_output_contains "${AGY_RULES_FILE}"
    [ ! -e "${AGY}" ] || fail "settings were seeded without rules"
    mkdir -p "$(dirname "${AGY}")"
    echo '{"theme": "dark"}' > "${AGY}"
    for content in '' '{ not json' '{}' '{"permissions": {"deny": []}}' \
        '{"permissions": {"deny": "x"}}' '{"permissions": {"deny": [1]}}'; do
        printf '%s' "${content}" > "${AGY_RULES_FILE}"
        run init
        [ "${status}" -ne 0 ] || fail "accepted rules: '${content}'"
        assert_output_contains "ERROR"
        assert_output_contains "${AGY_RULES_FILE}"
        [ "$(cat "${AGY}")" = '{"theme": "dark"}' ] || fail "settings changed for rules: '${content}'"
    done
}

@test "converges new managed deny rules into existing agy settings without overwriting user keys" {
    mkdir -p "$(dirname "${AGY}")"
    cat > "${AGY}" <<'EOF'
{"agentMode": "manual", "theme": "dark",
 "permissions": {"allow": ["command(ls)"], "deny": ["command(curl)", "command(gh)"]}}
EOF
    init
    init   # idempotent: a second run must not duplicate rules
    [ "$(jq -r .agentMode "${AGY}")" = "manual" ]                 # user scalar wins
    [ "$(jq -r .theme "${AGY}")" = "dark" ]                       # unrelated user key kept
    [ "$(jq -r .enableTerminalSandbox "${AGY}")" = "false" ]      # missing managed scalar added
    [ "$(jq -c .permissions.allow "${AGY}")" = '["command(ls)"]' ]
    [ "$(jq -r '.permissions.deny[0]' "${AGY}")" = "command(curl)" ]  # user rules first, kept
    # every managed rule present exactly once, and nothing else added
    [ "$(jq --argjson m "$(managed_deny)" '[$m[] as $r | [.permissions.deny[] | select(. == $r)] | length == 1] | all' "${AGY}")" = "true" ]
    [ "$(jq '.permissions.deny | length' "${AGY}")" -eq "$(($(managed_deny | jq length) + 1))" ]
}

@test "adds the managed rules once to the settings an older image wrote, after the existing rules" {
    mkdir -p "$(dirname "${AGY}")"
    jq -n --argjson old "${OLD_DENY}" '{permissions: {deny: (["command(curl)"] + $old)}}' > "${AGY}"
    init
    init
    # The old rules stay, and those that are still managed aren't added a second time.
    jq -e --argjson old "${OLD_DENY}" --argjson m "$(managed_deny)" '
        (["command(curl)"] + $old) as $had | .permissions.deny == $had + ($m - $had)' "${AGY}" >/dev/null || fail "$(cat "${AGY}")"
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

# codex_top: the top-level lines of the codex config, without comments and blank lines.
codex_top() { awk '/^\[/ {exit} /^[^#]/' "${CODEX}"; }

@test "turns off codex's update dialog in a new and in an existing config, but keeps the user's value" {
    init
    [ "$(codex_top)" = 'approval_policy = "never"
sandbox_mode = "danger-full-access"
check_for_update_on_startup = false' ] || fail "$(cat "${CODEX}")"
    # As image 0.2.6 left it, with a table that codex added.
    printf 'approval_policy = "never"\nsandbox_mode = "danger-full-access"\n\n[projects."/x"]\ntrust_level = "trusted"\n' > "${CODEX}"
    init
    init
    [ "$(codex_top | grep -c '^check_for_update_on_startup = false$')" -eq 1 ] || fail "$(cat "${CODEX}")"
    [ "$(codex_top | wc -l)" -eq 3 ] || fail "$(cat "${CODEX}")"
    grep -qx 'trust_level = "trusted"' "${CODEX}"
    printf 'check_for_update_on_startup = true\n' > "${CODEX}"
    init
    [ "$(grep '^check_for_update_on_startup' "${CODEX}")" = "check_for_update_on_startup = true" ] || fail "$(cat "${CODEX}")"
}

@test "devcontainer.json: one runArgs, with no-new-privileges and without --env-file" {
    local json="${REPO_ROOT}/.devcontainer/devcontainer.json" active
    # All its comments are whole lines.
    active="$(sed '/^[[:space:]]*\/\//d' "${json}")"
    [ "$(jq -c .runArgs <<<"${active}")" = '["--security-opt=no-new-privileges:true"]' ] || fail "$(jq -c .runArgs <<<"${active}")"
    # jq would only see the last of several. A commented-out one invites a second when it is uncommented.
    [ "$(grep -c '"runArgs"' "${json}")" -eq 1 ] || fail "$(grep -n '"runArgs"' "${json}")"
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

# The PROMPT_COMMAND line in .bashrc.
prompt_line() {
    grep 'PROMPT_COMMAND' "${HOME}/.bashrc"
}

# The lines written by base images 0.2.1 to 0.2.5, and by 0.2.0 and earlier.
OLD_PROMPT_LINES=(
    'case ";${PROMPT_COMMAND:-};" in *";history -a;"*|*"; history -a;"*) ;; *) export PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}" ;; esac'
    "export PROMPT_COMMAND='history -a'"
)

@test "replaces the PROMPT_COMMAND line of older images in place, once" {
    mkdir -p "${HOME}/.local/share/bash-history"
    init
    new="$(prompt_line)"
    [ "$(wc -l <<<"${new}")" -eq 1 ] || fail "${new}"
    hist='export HISTFILE="${HOME}/.local/share/bash-history/.bash_history"'
    for old in "${OLD_PROMPT_LINES[@]}"; do
        [ "${old}" != "${new}" ] || fail "still writes the old line: ${old}"
        printf '%s\n' "# before" "${hist}" "${old}" "# after" > "${HOME}/.bashrc"
        init
        init
        [ "$(cat "${HOME}/.bashrc")" = "$(printf '%s\n' "# before" "${hist}" "${new}" "# after")" ] || fail "$(cat "${HOME}/.bashrc")"
    done
}

@test "adds history persistence once, also next to a replaced PROMPT_COMMAND line" {
    mkdir -p "${HOME}/.local/share/bash-history"
    for before in "# mine" "${OLD_PROMPT_LINES[@]}"; do
        printf '%s\n' "${before}" > "${HOME}/.bashrc"
        init
        init
        [ "$(grep -c 'HISTFILE=.*/bash-history' "${HOME}/.bashrc")" -eq 1 ] || fail "$(cat "${HOME}/.bashrc")"
        [ "$(prompt_line | wc -l)" -eq 1 ] || fail "$(cat "${HOME}/.bashrc")"
    done
}

@test "the PROMPT_COMMAND line chains an inherited hook once and stops exporting the variable" {
    mkdir -p "${HOME}/.local/share/bash-history"
    init
    LINE="$(prompt_line)"
    export LINE
    # Prints the value in the shell that ran the line, and in a child process.
    script='for _ in $(seq "$1"); do eval "${LINE}"; done
        printf "%s|%s" "${PROMPT_COMMAND}" "$(printenv PROMPT_COMMAND || echo unset)"'
    for times in 1 2; do
        run env PROMPT_COMMAND=vscode_hook bash -c "${script}" _ "${times}"
        [ "${output}" = "history -a; vscode_hook|unset" ] || fail "run ${times}x, inherited hook: ${output}"
        run env PROMPT_COMMAND="history -a; vscode_hook" bash -c "${script}" _ "${times}"
        [ "${output}" = "history -a; vscode_hook|unset" ] || fail "run ${times}x, already chained: ${output}"
        run env -u PROMPT_COMMAND bash -c "${script}" _ "${times}"
        [ "${output}" = "history -a|unset" ] || fail "run ${times}x, nothing inherited: ${output}"
    done
}

@test "installs the three Herdr integrations" {
    init
    run cat "${BATS_TEST_TMPDIR}/herdr.log"
    assert_output_contains "integration install antigravity-cli"
    assert_output_contains "integration install claude"
    assert_output_contains "integration install codex"
}
