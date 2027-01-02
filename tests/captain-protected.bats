#!/usr/bin/env bats
# scripts/captain.sh check-pr: the protected files, and how the changed files are found (spec 0004 §4.5; ADR-0015)

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load captain-helper
    captain_setup
}

# The list of spec 0004 §4.5, with a file in each folder. The names that count in every folder are here twice.
PROTECTED=".agenticwork.json
.devcontainer.json
.devcontainer/post-create.sh
.github/rulesets/main.json
.github/workflows/ci.yml
base-image/guards/hook.sh
scripts/captain.sh
scripts/render-guards.sh
scripts/setup-github.sh
.agents/guards.json
.agents/hooks.json
.agents/skills/captain/SKILL.md
.agents/skills/x/CLAUDE.md
.agents/skills/x/.agents/y
.agents/skills/x/.claude/settings.json
.agents/skills/x/.mcp.json"
for name in AGENTS.md AGENTS.override.md CLAUDE.md CLAUDE.local.md GEMINI.md .mcp.json \
    .claude/settings.json .codex/config.toml .gemini/settings.json .agents/rules/x.md .agent/x _agents/x _agent/x; do
    PROTECTED+=$'\n'"${name}"$'\n'"sub/dir/${name}"
done
PROTECTED+=$'\n'"sub/.agents/skills/x/SKILL.md"
PROTECTED="$(LC_ALL=C sort <<<"${PROTECTED}")"

# protected_project: a main that has all of them
protected_project() {
    local path
    while IFS= read -r path; do
        mkdir -p "${SEED}/$(dirname "${path}")"
        [ -e "${SEED}/${path}" ] || printf 'one\ntwo\nthree\n%s\n' "${path}" > "${SEED}/${path}"
    done <<<"${PROTECTED}"
    project
}

# list_paths: set the array $paths to the files of the list, without mapfile, which bash 3.2 lacks
list_paths() {
    local path
    paths=()
    while IFS= read -r path; do paths+=("${path}"); done <<<"${PROTECTED}"
}

# protected_are <file>...: check-pr refuses the PR and names exactly these files, in any order
protected_are() {
    local want
    want="$(printf '  %s\n' "$@" | LC_ALL=C sort)"
    not_mergeable "protected files" "so the human merges it" --reviewer codex
    [ "$(grep '^  ' <<<"${stderr}")" = "${want}" ] || fail "expected:" "${want}" "--- got:" "${stderr}"
}

# add <file>...: write new files on the seed's branch
add() {
    local path
    for path in "$@"; do
        mkdir -p "$(dirname "${SEED}/${path}")"
        echo x > "${SEED}/${path}"
    done
}

@test "each protected path is refused if it is changed" {
    protected_project
    list_paths
    branch plan/x
    for path in "${paths[@]}"; do echo more >> "${SEED}/${path}"; done
    open_pr
    protected_are "${paths[@]}"
}

@test "each protected path is refused if it is deleted" {
    protected_project
    list_paths
    branch plan/x
    in_seed rm -q -- "${paths[@]}"
    open_pr
    protected_are "${paths[@]}"
}

@test "each protected path is refused if it is renamed, under the old and the new path" {
    protected_project
    list_paths
    branch plan/x
    for i in "${!paths[@]}"; do in_seed mv -- "${paths[i]}" "src/elsewhere-${i}"; done
    open_pr
    protected_are "${paths[@]}"
    in_seed mv src/a.txt src/CLAUDE.md
    open_pr
    protected_are "${paths[@]}" src/CLAUDE.md
}

@test "a single protected file is enough" {
    project
    for path in sub/CLAUDE.md .codex/config.toml .devcontainer.json .agents/skills/x/_agent/y; do
        branch plan/x
        add "${path}"
        open_pr
        protected_are "${path}"
    done
}

@test "a protected path is refused in other upper and lower case, and with an odd name" {
    protected_project
    branch plan/x
    paths=(agents.MD .GitHub/Workflows/new.yml Scripts/Captain.sh ".github/workflows/with space.yml" docs/claude.md
        .agents/skills/CAPTAIN/x .Agents/skills/x/SKILL.md .agents/SKILLS/x/SKILL.md .agents/skills/x/.Claude/y
        -x/AGENTS.md $'\xc3\xbc "q"/GEMINI.md' 'a\b/.mcp.json' '*/.codex/[x]' '.claude/a\b "c" $(d) `e`')
    add "${paths[@]}" $'.github/workflows/a\nb "\xc3\xbc".yml' $'a\nb/CLAUDE.md' $'.gemini/\t'
    open_pr
    protected_are "${paths[@]}" $'.github/workflows/a?b "\xc3\xbc".yml' 'a?b/CLAUDE.md' '.gemini/?'
}

@test "a link or a file in the place of a protected folder, or of a folder above a protected path, is refused" {
    project
    for path in .claude sub/.codex .agents .agents/skills .agents/skills/x .agents/skills/captain .github base-image .devcontainer; do
        branch plan/x
        in_seed clean -qfd
        mkdir -p "$(dirname "${SEED}/${path}")"
        ln -s src "${SEED}/${path}"
        open_pr
        protected_are "${path}"
    done
}

@test "a submodule in the place of a skill is refused, also if .gitmodules asks to ignore it" {
    project
    branch plan/x
    printf '[submodule "x"]\n\tpath = .agents/skills/x\n\turl = ./x\n\tignore = all\n' > "${SEED}/.gitmodules"
    in_seed add .gitmodules
    in_seed update-index --add --cacheinfo "160000,$(in_seed rev-parse main),.agents/skills/x"
    in_seed commit -qm "submodule"
    mkdir -p "${SEED}/.agents/skills/x"
    open_pr
    protected_are .agents/skills/x
}

@test "names that only look like a protected path are fine, and so are the project's own skills" {
    project
    branch plan/x
    skills=(.agents/skills/captain-x/SKILL.md .agents/skills/work-task/SKILL.md .agents/skills/work-task/captain/x .agents/skills/x/scripts/captain.sh)
    add docs/CLAUDE.md.txt docs/my-CLAUDE.md src/claude/x src/agents/x AGENTS.md.txt .github/workflows-old/x scripts/captain.shx \
        docs/scripts/captain.sh docs/.agenticwork.json sub/.devcontainer/x .claude-old/x .mcp.json.bak/x _agents_/x \
        $'AGENTS.md\nx' $'x\nAGENTS.md' ' AGENTS.md' 'CLAUDE.md\x' '"CLAUDE.md"' $'\xc3\xbcCLAUDE.md' "${skills[@]}"
    open_pr
    mergeable --reviewer codex
    # A skill is still a gate change.
    want="$(printf '  %s\n' .github/workflows-old/x scripts/captain.shx "${skills[@]}" | LC_ALL=C sort)"
    [ "${output#*Gate changes:$'\n'}" = "${want}" ] || fail "${output}"
}

@test "if the changed files can't be compared with the lists, check-pr stops with exit code 1" {
    project
    task_pr
    printf '#!/bin/sh\ncase "${WANTED+x}" in x) exit 2 ;; esac\nexec %s "$@"\n' "$(command -v awk)" > "${STUB_GH_DIR}/bin/awk"
    chmod +x "${STUB_GH_DIR}/bin/awk"
    unreadable "could not search the changed files"
}

@test "a protected file is found behind more than 100 others" {
    project
    branch plan/x
    mkdir "${SEED}/many"
    for i in {1..350}; do echo "${i}" > "${SEED}/many/${i}"; done
    open_pr
    mergeable --reviewer codex
    echo x > "${SEED}/scripts/setup-github.sh"
    open_pr
    not_mergeable "protected files" "scripts/setup-github.sh" --reviewer codex
}

@test "what main changed since the branch left it is not the PR's change" {
    project
    task_pr
    in_seed checkout -q main
    echo rules > "${SEED}/AGENTS.md"
    push_main "the human changed the rules"
    green_on "$(in_seed rev-parse main)"
    mergeable
}

@test "with several commits where the branch left main, a protected change can't hide behind one of them" {
    echo old > "${SEED}/AGENTS.md"
    project
    in_seed checkout -q -b side
    echo side > "${SEED}/src/side.txt"
    in_seed add -A
    in_seed commit -qm "side"
    in_seed checkout -q main
    echo new > "${SEED}/AGENTS.md"
    in_seed commit -qam "new rules"
    in_seed branch rules
    in_seed merge -q --no-ff -m "main merges side" side
    in_seed push -q "${HUB}/widgets.git" main
    green_on "$(in_seed rev-parse main)"
    # The branch merges the same two commits, but keeps the old rules.
    for order in "rules side" "side rules"; do
        in_seed checkout -q -f -B plan/x "${order% *}"
        in_seed merge -q --no-commit --no-ff "${order#* }"
        echo old > "${SEED}/AGENTS.md"
        open_pr
        [ "$(in_seed merge-base --all main HEAD | wc -l)" -eq 2 ]
        not_mergeable "protected files" "AGENTS.md" --reviewer codex
    done
}

@test "a shallow clone is refused" {
    project
    task_pr
    git -C "${CLONE}" rev-parse HEAD > "${CLONE}/.git/shallow"
    unreadable "shallow clone"
}

@test "nothing of the branch runs, and its attributes don't count" {
    project
    pwned="${BATS_TEST_TMPDIR}/pwned"
    for name in diff.evil.command diff.evil.textconv filter.evil.smudge filter.evil.clean merge.evil.driver diff.external; do
        git -C "${CLONE}" config "${name}" "touch ${pwned}; cat"
    done
    branch task/t-1-do-it
    task t-1.md t-1 completed approved
    printf '* diff=evil filter=evil merge=evil\n' > "${SEED}/.gitattributes"
    mkdir -p "${SEED}/.githooks"
    printf '#!/bin/sh\ntouch "%s"\n' "${pwned}" > "${SEED}/.githooks/post-checkout"
    open_pr
    mergeable
    assert_output_contains "  .githooks/post-checkout"
    [ ! -e "${pwned}" ] || fail "a program ran"
    [ ! -e "${CLONE}/.gitattributes" ] || fail "the branch was checked out"
}
