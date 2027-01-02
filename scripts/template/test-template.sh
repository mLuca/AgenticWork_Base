#!/usr/bin/env bash
# Runs the template's bats files, several at a time (tpl-077). Template only; `just init-project` deletes
# this folder.
#
#   bash scripts/template/test-template.sh <folder>      (also `just test-template`, for tests/)
#
#   TEST_JOBS   files at a time; by default as many as there are cores, at most 12
#   TEST_SHARD  <k>/<n>, for example 2/3: only part k of n of the files, as in CI (tpl-084). Parts 1 to n
#               together have every file exactly once
#   TEST_ALONE_SECONDS   from how many seconds on the note below appears; 30 by default, shorter in the tests
#
# Every file is a bats run of its own, so files must not share anything outside their temporary folders.
# (`bats --jobs` needs GNU parallel, which the image doesn't have.) Every file runs, whatever happens to
# the others. A file fails if bats fails, if fewer tests ran than it has, or if it has none; the whole
# output of the failed files comes at the end. Then come the three slowest files, and a note if one file ran
# alone for long after all others had finished (tpl-085). Both only inform: times depend on the load.
# Exit codes: 0 all tests of all files passed, 1 otherwise, 130 or 143 after Ctrl-C or SIGTERM.
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

[ "$#" -eq 1 ] || die "usage: test-template.sh <folder with bats files>"
command -v bats >/dev/null 2>&1 || die "bats not found in PATH (run inside devcontainer)."

JOBS="${TEST_JOBS:-}"
if [ -z "${JOBS}" ]; then
    JOBS="$(nproc)"
    [ "${JOBS}" -le 12 ] || JOBS=12
fi
[[ "${JOBS}" =~ ^[1-9][0-9]*$ ]] || die "TEST_JOBS must be a whole number from 1, not '${JOBS}'."
ALONE_SECONDS="${TEST_ALONE_SECONDS:-30}"
[[ "${ALONE_SECONDS}" =~ ^(0|[1-9][0-9]*)$ ]] || die "TEST_ALONE_SECONDS must be a whole number, not '${ALONE_SECONDS}'."
part=""
if [ -n "${TEST_SHARD+set}" ]; then   # an empty value is an error: it would silently run everything
    [[ "${TEST_SHARD}" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] && [ "${BASH_REMATCH[1]}" -le "${BASH_REMATCH[2]}" ] \
        || die "TEST_SHARD must be <k>/<n> with k from 1 to n, for example 2/3, not '${TEST_SHARD}'."
    part_number="${BASH_REMATCH[1]}" parts="${BASH_REMATCH[2]}" part="part ${TEST_SHARD}: "
fi

shopt -s nullglob
files=("$1"/*.bats)
[ "${#files[@]}" -gt 0 ] || die "no bats files in $1."
# The long files first, because one that starts last would run alone at the end: those with bats' tag `slow`
# (`# bats file_tags=slow`), then the others by size.
mapfile -t files < <(LC_ALL=C ls -S -- "${files[@]}")
slow=() others=()
for file in "${files[@]}"; do
    if grep -qE '^# bats file_tags=(.*[, ])?slow *(,|$)' "${file}"; then slow+=("${file}"); else others+=("${file}"); fi
done
files=("${slow[@]}" "${others[@]}")
total="${#files[@]}"
# The files go to the parts in turn, in this order, so every part gets its share of the long ones.
if [ -n "${part}" ]; then
    mine=()
    for ((i = part_number - 1; i < total; i += parts)); do mine+=("${files[i]}"); done
    [ "${#mine[@]}" -gt 0 ] || die "part ${TEST_SHARD} has no files: $1 has only ${total}."
    files=("${mine[@]}")
fi

LOGS="$(mktemp -d)"
declare -A running=() started=()   # by process ID: the file, and when it started
failed=() times=()   # times: "<seconds> <file>" of every finished file
alone_since=""       # when only one file was left; stays empty if files never ran side by side
tests=0 skipped=0

# Every bats run is a process group of its own (`set -m`), so a stopped run can end all of its processes.
stop() {
    local pid i
    trap '' INT TERM
    echo "==> Stopped; ending the running tests." >&2
    # SIGINT first: with it bats still runs the teardown of the current tests.
    for pid in "${!running[@]}"; do kill -INT -- "-${pid}" 2>/dev/null || true; done
    for ((i = 0; i < 100; i++)); do
        for pid in "${!running[@]}"; do
            kill -0 -- "-${pid}" 2>/dev/null || unset "running[${pid}]"
        done
        [ "${#running[@]}" -gt 0 ] || break
        sleep 0.1
    done
    for pid in "${!running[@]}"; do kill -KILL -- "-${pid}" 2>/dev/null || true; done
    exit "$1"
}
trap 'rm -rf "${LOGS}"' EXIT
trap 'stop 130' INT
trap 'stop 143' TERM
set -m

# log_of <file>
log_of() { printf '%s/%s.log' "${LOGS}" "$(basename "$1")"; }

# finished <process ID> <exit code> <time it ended>: judge the file's run and print its line.
finished() {
    local file="${running[$1]}" seconds=$(($3 - started[$1])) log planned ran problem=""
    unset "running[$1]"
    times+=("${seconds} ${file}")
    log="$(log_of "${file}")"
    planned="$(sed -n 's/^1\.\.\([0-9][0-9]*\)$/\1/p' "${log}" | head -n 1)"
    ran="$(grep -cE '^(not )?ok [0-9]' "${log}" || true)"
    tests=$((tests + ran))
    skipped=$((skipped + $(grep -cE '^ok [0-9]+ .*# skip' "${log}" || true)))
    if [ "${planned:-0}" -eq 0 ] && [ "${ran}" -eq 0 ]; then
        problem="no tests ran, bats exit code $2"
    elif [ "${ran}" -ne "${planned:-0}" ]; then
        problem="${ran} of ${planned:-0} tests ran, bats exit code $2"
    elif [ "$2" -ne 0 ]; then
        problem="bats exit code $2"
    fi
    if [ -n "${problem}" ]; then
        failed+=("${file}")
        echo "    FAILED ${file} (${problem}, ${seconds} s)"
    else
        echo "    ok     ${file} (${ran} tests, ${seconds} s)"
    fi
}

echo "==> ${part}${#files[@]}${part:+ of ${total}} bats files, ${JOBS} at a time (TEST_JOBS)"
next=0
while [ "${next}" -lt "${#files[@]}" ] || [ "${#running[@]}" -gt 0 ]; do
    if [ "${next}" -lt "${#files[@]}" ] && [ "${#running[@]}" -lt "${JOBS}" ]; then
        file="${files[next]}"
        next=$((next + 1))
        bats --formatter tap "${file}" > "$(log_of "${file}")" 2>&1 < /dev/null &
        running[$!]="${file}"
        started[$!]="${SECONDS}"
        continue
    fi
    rc=0
    wait -n -p pid "${!running[@]}" || rc=$?
    now="${SECONDS}"
    last="${running[${pid}]}"
    finished "${pid}" "${rc}" "${now}"
    if [ "${next}" -eq "${#files[@]}" ] && [ "${#running[@]}" -eq 1 ]; then alone_since="${now}"; fi
done

for file in "${files[@]}"; do
    grep -hE '^ok [0-9]+ .*# skip' "$(log_of "${file}")" | sed "s|^|    skipped in ${file}: |" || true
done
for file in "${failed[@]}"; do
    printf '\n==> Output of %s\n' "${file}"
    cat "$(log_of "${file}")"
done
[ "${#failed[@]}" -eq 0 ] || echo
slowest="$(printf '%s\n' "${times[@]}" | sort -rn | sed -n '1,3 s/^\([0-9]*\) \(.*\)$/\2 (\1 s)/p' | paste -sd, | sed 's/,/, /g')"
echo "==> Slowest files: ${slowest}"
if [ -n "${alone_since}" ] && [ "$((now - alone_since))" -ge "${ALONE_SECONDS}" ]; then
    echo "==> Note: ${last} ran alone for the last $((now - alone_since)) s, after all others had finished. Splitting it by topic would make the run shorter."
fi
echo "==> ${part}${tests} tests in ${#files[@]} files, ${skipped} skipped, ${SECONDS} s; ${#failed[@]} failed files${failed[*]:+: ${failed[*]}}"
[ "${#failed[@]}" -eq 0 ]
