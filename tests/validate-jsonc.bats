#!/usr/bin/env bats
# scripts/validate-jsonc.js: JSONC (comments + trailing commas) validator used by `just validate-json`.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
}

validate() {
    node "${REPO_ROOT}/scripts/validate-jsonc.js" "$@"
}

# Print JSON.stringify(JSON.parse(stripJsonc(<file>))) using the script's own stripJsonc, loaded
# without running its main(), so tests can check that values inside strings are left intact.
parsed() {
    node -e '
        const fs = require("fs");
        const src = fs.readFileSync(process.argv[1], "utf8").replace(/^#!.*\n/, "");
        const fakeProcess = { argv: [], exitCode: 0 };
        const quiet = { error() {}, log() {} };
        const strip = new Function("require", "process", "console", src + "\nreturn stripJsonc;")(require, fakeProcess, quiet);
        console.log(JSON.stringify(JSON.parse(strip(fs.readFileSync(process.argv[2], "utf8")))));
    ' "${REPO_ROOT}/scripts/validate-jsonc.js" "$1"
}

@test "accepts plain JSON" {
    printf '{"a": [1, 2], "b": {"c": null}}\n' > f.json
    run validate f.json
    [ "${status}" -eq 0 ]
}

@test "accepts line and block comments" {
    cat > f.jsonc <<'EOF'
// leading comment
{
  /* block
     comment */ "a": 1, // trailing comment
  "b": /* inline */ 2
}
EOF
    run validate f.jsonc
    [ "${status}" -eq 0 ]
}

@test "accepts trailing commas in objects and arrays, also before a comment" {
    cat > f.jsonc <<'EOF'
{
  "a": [1, 2, ],
  "b": {"c": 3,},
  "d": 4, // last one
}
EOF
    run validate f.jsonc
    [ "${status}" -eq 0 ]
}

@test "keeps // and /* inside strings" {
    printf '{"url": "https://example.com/a", "glob": "src/*.js", "c": "/* not a comment */"} // real\n' > f.jsonc
    run validate f.jsonc
    [ "${status}" -eq 0 ]
    run parsed f.jsonc
    [ "${output}" = '{"url":"https://example.com/a","glob":"src/*.js","c":"/* not a comment */"}' ]
}

@test "keeps ,] and ,} inside strings while still dropping real trailing commas" {
    printf '{"a": "x,]", "b": "y,}", "c": [",]",],}\n' > f.jsonc
    run validate f.jsonc
    [ "${status}" -eq 0 ]
    run parsed f.jsonc
    [ "${output}" = '{"a":"x,]","b":"y,}","c":[",]"]}' ]
}

@test "handles escaped quotes and backslashes inside strings" {
    # An escaped quote directly before `//`: if escapes were ignored, the string would end early
    # and the rest of the line would be stripped as a comment.
    printf '{"a": "q\\"// not a comment", "b": "\\\\", "c": 1,}\n' > f.jsonc
    run validate f.jsonc
    [ "${status}" -eq 0 ]
    run parsed f.jsonc
    [ "${output}" = '{"a":"q\"// not a comment","b":"\\","c":1}' ]
}

@test "rejects malformed JSON with a non-zero exit and names the file" {
    printf '{"a": 1 "b": 2}\n' > bad.json
    run validate bad.json
    [ "${status}" -eq 1 ]
    assert_output_contains "bad.json:"
}

@test "rejects a lone comma ([,] and {,} are not trailing commas)" {
    printf '[,]\n' > a.json
    printf '{,}\n' > b.json
    run validate a.json
    [ "${status}" -eq 1 ]
    run validate b.json
    [ "${status}" -eq 1 ]
}

@test "rejects an unterminated block comment" {
    printf '{"a": 1 /* never closed\n' > bad.json
    run validate bad.json
    [ "${status}" -eq 1 ]
    assert_output_contains "Unterminated"
}

@test "reports every bad file and still fails when one of several files is bad" {
    printf '{"ok": true}\n' > good.json
    printf '{oops}\n' > bad1.json
    printf '[1 2]\n' > bad2.json
    run validate good.json bad1.json bad2.json
    [ "${status}" -eq 1 ]
    assert_output_contains "bad1.json:"
    assert_output_contains "bad2.json:"
    assert_output_lacks "good.json:"
}

@test "exits 2 with usage when no file is given" {
    run validate
    [ "${status}" -eq 2 ]
    assert_output_contains "Usage"
}
