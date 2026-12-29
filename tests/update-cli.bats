#!/usr/bin/env bats
# scripts/update-cli.sh (`just update-cli`, tpl-056): another version of claude, codex, agy or herdr in the
# running container. Everything the script starts or downloads is a stub, HOME is a temporary folder, and
# the container's own ~/.local/bin is not in PATH, so no test needs network or touches a real CLI.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    JUST="$(command -v just)"
    export HOME="${PWD}/home" STUB="${PWD}/stub" AGENTIC_WORK_CONTAINER=1 CLI_VERSIONS_FILE="${PWD}/cli-versions"
    BIN="${HOME}/.local/bin"
    IMAGE_BIN="${PWD}/image-bin" # stands for /usr/bin, where the image has its codex
    PATH="${PWD}/tools:${IMAGE_BIN}:/usr/local/bin:/usr/bin:/bin"
    unset CLAUDE_CONFIG_DIR CODEX_HOME AGY_CLI_DISABLE_AUTO_UPDATE DISABLE_AUTOUPDATER
    mkdir -p "${BIN}" "${HOME}/.claude" "${HOME}/.codex" "${HOME}/.gemini" "${STUB}/www" tools "${IMAGE_BIN}"
    : > "${STUB}/calls"
    stub_tools
    machine x86_64

    program "${HOME}/.local/share/claude/versions/2.0.1" claude 2.0.1
    ln -s "${HOME}/.local/share/claude/versions/2.0.1" "${BIN}/claude"
    program "${IMAGE_BIN}/codex" codex-cli 0.100.0
    program "${BIN}/agy" "" 1.0.1
    program "${BIN}/herdr" herdr 0.5.1
    echo 'status: not running' > "${STUB}/herdr-status"

    echo 2.0.3 > "${STUB}/www/claude-latest"
    echo 0.100.3 > "${STUB}/npm-latest"
    release agy 1.0.2
    release agy 1.0.3 latest
    release herdr 0.5.2
    release herdr 0.5.3 latest
    printf '%s\n' 'claude 2.0.1' 'codex 0.100.0' 'agy 1.0.1' 'herdr 0.5.1' > "${CLI_VERSIONS_FILE}"
}

# program <path> <name> <version> [<exit code>]: a CLI that prints "<name> <version>". It also answers the
# commands that update-cli.sh gives to the installed claude and herdr.
program() {
    mkdir -p "$(dirname "$1")"
    cat > "$1" <<EOF
#!/usr/bin/env bash
case "\$1" in
    --version) echo "${2:+$2 }$3"; exit ${4:-0} ;;
    install) exec claude-install "\$2" ;;
    status) echo "herdr \$*" >> "${STUB}/calls"; cat "${STUB}/herdr-status"; exit 0 ;;
    integration) echo "herdr-$3 \$*" >> "${STUB}/calls"; exit 0 ;;
esac
EOF
    chmod +x "$1"
}

machine() { echo "$1" > "${STUB}/machine"; }

# The URL is the file name in ${STUB}/www, with every / replaced; no such file means "not found".
stub_tools() {
    cat > tools/uname <<'EOF'
#!/usr/bin/env bash
cat "${STUB}/machine"
EOF
    cat > tools/pgrep <<'EOF'
#!/usr/bin/env bash
[ -e "${STUB}/codex-daemon" ] && echo 4711
EOF
    cat > tools/curl <<'EOF'
#!/usr/bin/env bash
out=/dev/stdout url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift ;;
        https://*) url="$1" ;;
    esac
    shift
done
echo "curl ${url}" >> "${STUB}/calls"
[ ! -e "${STUB}/offline" ] || { echo "curl: (6) Could not resolve host" >&2; exit 6; }
case "${url}" in
    https://downloads.claude.ai/claude-code-releases/latest) file=claude-latest ;;
    *) file="${url#https://}"; file="${file//\//_}" ;;
esac
[ -f "${STUB}/www/${file}" ] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
cat "${STUB}/www/${file}" > "${out}"
EOF
    # Like the real one: `install -g --prefix <folder>` links <folder>/bin/codex into lib/node_modules.
    cat > tools/npm <<'EOF'
#!/usr/bin/env bash
echo "npm $*" >> "${STUB}/calls"
[ ! -e "${STUB}/offline" ] || { echo "npm error network" >&2; exit 1; }
if [ "$1" = view ]; then cat "${STUB}/npm-latest"; exit; fi
while [ "$#" -gt 1 ]; do [ "$1" != --prefix ] || prefix="$2"; shift; done
mode="$(cat "${STUB}/install-mode" 2>/dev/null)" version="${1#@openai/codex@}" code=0
[ "${mode}" != fails ] || { echo "npm error 404" >&2; exit 1; }
[ "${mode}" != other ] || version=0.99.9
[ "${mode}" != broken ] || code=1
package="${prefix}/lib/node_modules/@openai/codex/bin"
mkdir -p "${package}" "${prefix}/bin"
printf '#!/usr/bin/env bash\necho "codex-cli %s"; exit %s\n' "${version}" "${code}" > "${package}/codex.js"
chmod +x "${package}/codex.js"
ln -s ../lib/node_modules/@openai/codex/bin/codex.js "${prefix}/bin/codex"
EOF
    # `claude install <version>`: puts the program into its versions folder and changes the link itself.
    cat > tools/claude-install <<'EOF'
#!/usr/bin/env bash
echo "claude install $1" >> "${STUB}/calls"
[ ! -e "${STUB}/offline" ] || { echo "network error" >&2; exit 1; }
mode="$(cat "${STUB}/install-mode" 2>/dev/null)" version="$1" code=0 versions="${HOME}/.local/share/claude/versions"
[ "${mode}" != fails ] || { echo "no such version" >&2; exit 1; }
[ "${mode}" != ignored ] || exit 0
[ "${mode}" != removes-old ] || { rm "${versions}"/*; exit 1; }
[ "${mode}" != other ] || version=1.9.9
[ "${mode}" != broken ] || code=1
[ "${mode}" != volume ] || versions="${HOME}/.claude/versions"
mkdir -p "${versions}"
sed "s/^    --version).*/    --version) echo \"${version} (Claude Code)\"; exit ${code} ;;/" "${HOME}/.local/bin/claude" > "${versions}/new"
chmod +x "${versions}/new"
mv "${versions}/new" "${versions}/${version}"
ln -sfn "${versions}/${version}" "${HOME}/.local/bin/claude"
EOF
    chmod +x tools/*
}

# release <agy|herdr> <version> [latest]: a GitHub release with one file for each architecture, whose program
# reports <version>. The API answer has the files' SHA-256.
release() {
    local cli="$1" version="$2" repo tag file work assets=""
    work="$(mktemp -d)"
    case "${cli}" in
        agy) repo=google-antigravity/antigravity-cli tag="${version}" ;;
        herdr) repo=herdrdev/herdr tag="v${version}" ;;
    esac
    for file in $(files_of "${cli}"); do
        if [ "${cli}" = agy ]; then
            program "${work}/antigravity" "" "${version}"
            echo "# ${file}" >> "${work}/antigravity"
            tar -czf "${work}/${file}" -C "${work}" antigravity
        else
            program "${work}/${file}" herdr "${version}"
            echo "# ${file}" >> "${work}/${file}"
        fi
        cp "${work}/${file}" "${STUB}/www/$(www "github.com/${repo}/releases/download/${tag}/${file}")"
        assets+="${assets:+,}{\"name\":\"${file}\",\"digest\":\"sha256:$(sha256sum "${work}/${file}" | cut -d' ' -f1)\"}"
    done
    echo "{\"tag_name\":\"${tag}\",\"assets\":[${assets}]}" > "${STUB}/www/$(www "api.github.com/repos/${repo}/releases/tags/${tag}")"
    [ "${3:-}" = latest ] || return 0
    if [ "${cli}" = agy ]; then
        cp "${STUB}/www/$(www "api.github.com/repos/${repo}/releases/tags/${tag}")" "${STUB}/www/$(www "api.github.com/repos/${repo}/releases/latest")"
    else
        echo "{\"version\":\"${version}\",\"protocol\":22}" > "${STUB}/www/herdr.dev_latest.json"
    fi
}

www() { echo "${1//\//_}"; }

files_of() {
    case "$1" in
        agy) echo agy_cli_linux_x64.tar.gz agy_cli_linux_arm64.tar.gz ;;
        herdr) echo herdr-linux-x86_64 herdr-linux-aarch64 ;;
    esac
}

# replace_file <cli> <version> <name> <reported version> [<exit code>]: change the file for x86_64 after its
# release; the checksum in the API answer follows, so only the program itself is wrong.
replace_file() {
    local cli="$1" version="$2" work old new path api
    work="$(mktemp -d)"
    path="$(find "${STUB}/www" -name "*_download_*${version}_*x*64*" ! -name '*aarch64*' ! -name '*arm64*')"
    api="$(find "${STUB}/www" -name "*_releases_tags_*${version}" | grep "$([ "${cli}" = agy ] && echo antigravity || echo herdrdev)")"
    old="$(sha256sum "${path}" | cut -d' ' -f1)"
    program "${work}/antigravity" "$3" "$4" "${5:-0}"
    if [ "${cli}" = agy ]; then tar -czf "${path}" -C "${work}" antigravity; else cp "${work}/antigravity" "${path}"; fi
    new="$(sha256sum "${path}" | cut -d' ' -f1)"
    sed -i "s/${old}/${new}/" "${api}"
    grep -q "${new}" "${api}" || fail "the fixture's checksum was not replaced"
}

update_cli() {
    bash "${REPO_ROOT}/scripts/update-cli.sh" "$@"
}

# version_in_path <cli>: what a new shell gets
version_in_path() {
    PATH="${BIN}:${PATH}" "$1" --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+'
}

# Every link in ~/.local/bin with its target, every file there with its inode, and leftovers next to it
snapshot() {
    find "${BIN}" -mindepth 1 \( -type l -printf '%p -> %l\n' -o -printf '%p %i\n' \) | sort
    find "${HOME}/.local" -mindepth 1 -maxdepth 1 | sort
}

# The versions that setup() installs
old_version() {
    case "$1" in claude) echo 2.0.1 ;; codex) echo 0.100.0 ;; agy) echo 1.0.1 ;; herdr) echo 0.5.1 ;; esac
}
new_version() {
    case "$1" in claude) echo 2.0.2 ;; codex) echo 0.100.2 ;; agy) echo 1.0.2 ;; herdr) echo 0.5.2 ;; esac
}

# assert_refused <text>: exit 1, says so, and nothing was asked or downloaded
assert_refused() {
    [ "${status}" -eq 1 ] || fail "status ${status}" "${output}"
    assert_output_contains "ERROR"
    assert_output_contains "$1"
    if grep -qE '^(curl|npm|claude)' "${STUB}/calls"; then fail "something was downloaded:" "$(cat "${STUB}/calls")"; fi
}

# assert_kept <cli> <snapshot before>: the update failed, said so, and changed nothing
assert_kept() {
    [ "${status}" -eq 1 ] || fail "$1: status ${status}" "${output}"
    assert_output_contains "ERROR"
    assert_output_contains "$1 $(old_version "$1") stays"
    [ "$(version_in_path "$1")" = "$(old_version "$1")" ] || fail "$1 is now $(version_in_path "$1")"
    [ "$(snapshot)" = "$2" ] || fail "$1: ~/.local changed:" "$2" "--- now:" "$(snapshot)"
}

@test "installs a given version of each CLI and prints the version before and after" {
    local cli
    for cli in claude codex agy herdr; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        [ "${status}" -eq 0 ] || fail "${cli}:" "${output}"
        assert_output_contains "${cli}: $(old_version "${cli}") -> $(new_version "${cli}")"
        [ "$(version_in_path "${cli}")" = "$(new_version "${cli}")" ] || fail "${cli} is $(version_in_path "${cli}")"
    done
    [ "$(find "${HOME}/.local" -mindepth 1 -maxdepth 1 | sort | xargs -n1 basename | xargs)" = "bin share" ] \
        || fail "leftovers:" "$(ls -A "${HOME}/.local")"
}

@test "installs the latest version by default and with 'latest'" {
    local cli version
    for cli in claude codex agy herdr; do
        case "${cli}" in claude) version=2.0.3 ;; codex) version=0.100.3 ;; agy) version=1.0.3 ;; herdr) version=0.5.3 ;; esac
        run update_cli "${cli}"
        [ "${status}" -eq 0 ] || fail "${cli}:" "${output}"
        [ "$(version_in_path "${cli}")" = "${version}" ] || fail "${cli} is $(version_in_path "${cli}")"
        update_cli "${cli}" "$(new_version "${cli}")"
        run update_cli "${cli}" latest
        [ "${status}" -eq 0 ] || fail "${cli}:" "${output}"
        [ "$(version_in_path "${cli}")" = "${version}" ] || fail "${cli} is $(version_in_path "${cli}")"
    done
}

@test "takes the file for the machine's architecture, and refuses an unknown one" {
    local arch cli
    for arch in x86_64 aarch64; do
        machine "${arch}"
        for cli in agy herdr; do
            : > "${STUB}/calls"
            update_cli "${cli}" "$(new_version "${cli}")"
            case "${cli}-${arch}" in
                agy-x86_64) grep -q '^# agy_cli_linux_x64.tar.gz$' "${BIN}/agy" ;;
                agy-aarch64) grep -q '^# agy_cli_linux_arm64.tar.gz$' "${BIN}/agy" ;;
                *) grep -q "^# herdr-linux-${arch}\$" "${BIN}/herdr" ;;
            esac || fail "wrong file for ${cli} on ${arch}:" "$(cat "${STUB}/calls")"
            update_cli "${cli}" latest
        done
    done
    machine riscv64
    for cli in agy herdr; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        [ "${status}" -eq 1 ]
        assert_output_contains "riscv64"
    done
}

@test "goes back to an older version, for codex without a second download" {
    local cli
    release agy 1.0.1
    release herdr 0.5.1
    for cli in claude codex agy herdr; do
        update_cli "${cli}" "$(new_version "${cli}")"
        update_cli "${cli}" latest
        update_cli "${cli}" "$(old_version "${cli}")"
        [ "$(version_in_path "${cli}")" = "$(old_version "${cli}")" ] || fail "${cli} is $(version_in_path "${cli}")"
    done
    : > "${STUB}/calls"
    update_cli codex 0.100.2
    [ "$(version_in_path codex)" = 0.100.2 ]
    ! grep -q '^npm install' "${STUB}/calls" || fail "$(cat "${STUB}/calls")"
}

@test "installs a codex version again if its folder is broken" {
    mkdir -p "${HOME}/.local/share/agentic-cli/codex/0.100.2/bin"
    run update_cli codex 0.100.2
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(version_in_path codex)" = 0.100.2 ]
}

@test "does nothing if the version is already installed" {
    local cli before
    before="$(snapshot)"
    for cli in claude codex agy herdr; do
        run update_cli "${cli}" "$(old_version "${cli}")"
        [ "${status}" -eq 0 ] || fail "${output}"
        assert_output_contains "already"
    done
    [ "$(snapshot)" = "${before}" ]
}

@test "a failed download leaves the old version of each CLI in place" {
    local cli before
    echo fails > "${STUB}/install-mode"
    rm "${STUB}"/www/github.com_*
    before="$(snapshot)"
    for cli in claude codex agy herdr; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        assert_kept "${cli}" "${before}"
    done
}

@test "a version that doesn't exist, or no network, leaves the old version in place" {
    local cli before
    before="$(snapshot)"
    for cli in agy herdr; do
        run update_cli "${cli}" 9.9.9
        assert_kept "${cli}" "${before}"
        assert_output_contains "9.9.9"
    done
    touch "${STUB}/offline"
    for cli in claude codex agy herdr; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        assert_kept "${cli}" "${before}"
        run update_cli "${cli}" latest
        assert_kept "${cli}" "${before}"
    done
}

@test "a wrong or missing checksum leaves the old version in place" {
    local cli before api
    before="$(snapshot)"
    for cli in agy herdr; do
        for api in "${STUB}"/www/api.github.com_*tags*; do
            sed -i -E 's/sha256:[0-9a-f]{8}/sha256:00000000/g' "${api}"
        done
        run update_cli "${cli}" "$(new_version "${cli}")"
        assert_kept "${cli}" "${before}"
        assert_output_contains "checksum"
        for api in "${STUB}"/www/api.github.com_*tags*; do
            sed -i -E 's/"sha256:[0-9a-f]*"/null/g' "${api}"
        done
        run update_cli "${cli}" "$(new_version "${cli}")"
        assert_kept "${cli}" "${before}"
        assert_output_contains "checksum"
        release agy 1.0.2
        release herdr 0.5.2
    done
}

@test "a program that doesn't start leaves the old version of each CLI in place" {
    local cli before
    echo broken > "${STUB}/install-mode"
    replace_file agy 1.0.2 "" 1.0.2 1
    replace_file herdr 0.5.2 herdr 0.5.2 1
    before="$(snapshot)"
    for cli in claude codex agy herdr; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        assert_kept "${cli}" "${before}"
    done
}

@test "a program that reports another version leaves the old version of each CLI in place" {
    local cli before
    echo other > "${STUB}/install-mode"
    replace_file agy 1.0.2 "" 1.0.2-rc1
    replace_file herdr 0.5.2 herdr 0.5.9
    before="$(snapshot)"
    for cli in claude codex agy herdr; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        assert_kept "${cli}" "${before}"
    done
}

@test "an installer of claude that reports success but changes nothing is a failure" {
    local before
    echo ignored > "${STUB}/install-mode"
    before="$(snapshot)"
    run update_cli claude 2.0.2
    assert_kept claude "${before}"
}

@test "says so if claude's installer also removed the old version" {
    echo removes-old > "${STUB}/install-mode"
    run update_cli claude 2.0.2
    [ "${status}" -eq 1 ]
    assert_output_contains "claude 2.0.1 no longer starts"
    assert_output_lacks "stays"
}

@test "herdr is refused while a server runs or its status can't be read; the others are not" {
    local answer before cli
    before="$(snapshot)"
    for answer in 'status: running' 'status: starting' 'status: not running (stale)' 'something else' ''; do
        printf '%s\n' "${answer}" 'socket: /x/herdr.sock' > "${STUB}/herdr-status"
        run update_cli herdr 0.5.2
        assert_refused "just herdr-stop"
        [ "$(snapshot)" = "${before}" ] || fail "'${answer}' changed something"
    done
    for cli in claude codex agy; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        [ "${status}" -eq 0 ] || fail "${output}"
    done
}

@test "herdr is refused if a server started during the download" {
    local before
    before="$(snapshot)"
    mv tools/curl tools/curl-stub
    printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *releases/download*) echo "status: running" > "${STUB}/herdr-status" ;; esac' \
        'exec curl-stub "$@"' > tools/curl
    chmod +x tools/curl
    run update_cli herdr 0.5.2
    assert_kept herdr "${before}"
    assert_output_contains "just herdr-stop"
}

@test "after a change of herdr, the new version installs its integrations" {
    local agent
    update_cli herdr 0.5.2
    for agent in antigravity-cli claude codex; do
        grep -qxF "herdr-0.5.2 integration install ${agent}" "${STUB}/calls" || fail "$(cat "${STUB}/calls")"
    done
    : > "${STUB}/calls"
    update_cli agy 1.0.2
    ! grep -q integration "${STUB}/calls" || fail "$(cat "${STUB}/calls")"
}

@test "says what to restart" {
    local cli
    for cli in claude codex agy; do
        run update_cli "${cli}" "$(new_version "${cli}")"
        assert_output_contains "restart"
        assert_output_lacks "herdr-start"
    done
    run update_cli herdr 0.5.2
    assert_output_contains "just herdr-start"
}

@test "codex: says that an open shell remembers the image's path, but only when the path changes" {
    run update_cli codex 0.100.2
    assert_output_contains "hash -r"
    run update_cli codex 0.100.3
    assert_output_lacks "hash -r"
}

@test "codex: says that a running background daemon keeps its own version" {
    run update_cli codex 0.100.2
    assert_output_lacks "daemon"
    touch "${STUB}/codex-daemon"
    run update_cli codex 0.100.3
    [ "${status}" -eq 0 ]
    assert_output_contains "daemon"
    run update_cli agy 1.0.2
    assert_output_lacks "daemon"
}

@test "says that claude and agy update themselves if the container doesn't switch that off" {
    run update_cli agy 1.0.2
    assert_output_contains "AGY_CLI_DISABLE_AUTO_UPDATE"
    run update_cli claude 2.0.2
    assert_output_contains "DISABLE_AUTOUPDATER"
    export AGY_CLI_DISABLE_AUTO_UPDATE=true DISABLE_AUTOUPDATER=1
    run update_cli agy 1.0.3
    assert_output_lacks "AGY_CLI_DISABLE_AUTO_UPDATE"
    run update_cli claude 2.0.3
    assert_output_lacks "DISABLE_AUTOUPDATER"
}

@test "no installed program resolves into a mounted volume" {
    local cli path
    for cli in claude codex agy herdr; do
        update_cli "${cli}" "$(new_version "${cli}")"
        path="$(readlink -f "${BIN}/${cli}")"
        case "${path}" in
            "${HOME}/.claude/"* | "${HOME}/.codex/"* | "${HOME}/.gemini/"*) fail "${cli} is ${path}" ;;
        esac
    done
    [ -z "$(find "${HOME}/.claude" "${HOME}/.codex" "${HOME}/.gemini" -type f)" ]
}

@test "a program that would land in a mounted volume leaves the old version in place" {
    local before
    before="$(snapshot)"
    echo volume > "${STUB}/install-mode"
    run update_cli claude 2.0.2
    assert_kept claude "${before}"
    assert_output_contains "${HOME}/.claude"
    mkdir -p "${HOME}/.codex/store" "${HOME}/.local/share"
    ln -s "${HOME}/.codex/store" "${HOME}/.local/share/agentic-cli"
    run update_cli codex 0.100.2
    assert_kept codex "${before}"
    assert_output_contains "${HOME}/.codex"
}

@test "without arguments it lists the installed, the image's and the latest versions and changes nothing" {
    local before
    update_cli agy 1.0.2
    before="$(snapshot)"
    run update_cli
    [ "${status}" -eq 0 ] || fail "${output}"
    grep -qE '^claude +2\.0\.1 +2\.0\.1 +2\.0\.3$' <<< "${output}" || fail "${output}"
    grep -qE '^codex +0\.100\.0 +0\.100\.0 +0\.100\.3$' <<< "${output}" || fail "${output}"
    grep -qE '^agy +1\.0\.2 +1\.0\.1 +1\.0\.3$' <<< "${output}" || fail "${output}"
    grep -qE '^herdr +0\.5\.1 +0\.5\.1 +0\.5\.3$' <<< "${output}" || fail "${output}"
    [ "$(snapshot)" = "${before}" ]
}

@test "the list shows unknown for what it can't find out, and exits 0" {
    touch "${STUB}/offline"
    run update_cli
    [ "${status}" -eq 0 ] || fail "${output}"
    grep -qE '^agy +1\.0\.1 +1\.0\.1 +unknown$' <<< "${output}" || fail "${output}"
    grep -qE '^claude +2\.0\.1 +2\.0\.1 +unknown$' <<< "${output}" || fail "${output}"
    rm "${STUB}/offline" "${CLI_VERSIONS_FILE}" "${BIN}/herdr"
    run update_cli
    [ "${status}" -eq 0 ] || fail "${output}"
    grep -qE '^codex +0\.100\.0 +unknown +0\.100\.3$' <<< "${output}" || fail "${output}"
    grep -qE '^herdr +unknown +unknown +0\.5\.3$' <<< "${output}" || fail "${output}"
}

@test "an unknown CLI and a malformed version are refused before anything is downloaded" {
    local version
    run update_cli taskmd 1.0.0
    assert_refused "taskmd"
    run update_cli "" 1.0.0
    assert_refused "claude, codex, agy or herdr"
    for version in 1.0 v1.0.0 1.0.0-rc1 '1.0.0 ' '1.0.0/../../x' '--force' stable $'1.0.0\n2.0.0' '$(touch pwned)'; do
        run update_cli claude "${version}"
        assert_refused "X.Y.Z"
    done
    run update_cli claude 2.0.2 extra
    assert_refused "Usage"
    [ ! -e pwned ]
}

@test "a malformed latest version is refused before it reaches a URL or an installer" {
    local cli before
    before="$(snapshot)"
    echo '<html>2.0.3</html>' > "${STUB}/www/claude-latest"
    echo '0.100.3 --registry=x' > "${STUB}/npm-latest"
    echo '{"tag_name":"../1.0.3"}' > "${STUB}/www/api.github.com_repos_google-antigravity_antigravity-cli_releases_latest"
    echo '{"version":null}' > "${STUB}/www/herdr.dev_latest.json"
    for cli in claude codex agy herdr; do
        run update_cli "${cli}"
        assert_kept "${cli}" "${before}"
    done
    ! grep -qE 'install|releases/(tags|download)' "${STUB}/calls" || fail "$(cat "${STUB}/calls")"
    run update_cli
    [ "${status}" -eq 0 ]
    [ "$(grep -cE ' unknown$' <<< "${output}")" -eq 4 ] || fail "${output}"
}

@test "refuses to run outside the container, also for the list" {
    unset AGENTIC_WORK_CONTAINER
    run update_cli claude 2.0.2
    assert_refused "AGENTIC_WORK_CONTAINER"
    run update_cli
    assert_refused "AGENTIC_WORK_CONTAINER"
}

@test "just update-cli passes its arguments on" {
    run "${JUST}" --justfile "${REPO_ROOT}/justfile" update-cli
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "2.0.3"
    run "${JUST}" --justfile "${REPO_ROOT}/justfile" update-cli claude 2.0.2
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(version_in_path claude)" = 2.0.2 ]
    run "${JUST}" --justfile "${REPO_ROOT}/justfile" update-cli agy
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(version_in_path agy)" = 1.0.3 ]
}

@test "no other recipe, script or skill updates a CLI" {
    cd "${REPO_ROOT}"
    run grep -rlE 'update-cli' scripts .agents .githooks template.just
    [ "${output}" = scripts/update-cli.sh ] || fail "${output}"
    [ "$(grep -c 'update-cli.sh' justfile)" -eq 1 ]
}
