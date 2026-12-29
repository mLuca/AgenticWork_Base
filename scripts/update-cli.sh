#!/usr/bin/env bash
# Tries another version of claude, codex, agy or herdr in the running container (`just update-cli`).
#
# The change survives a restart of the container. The next rebuild brings back the image's versions, so
# nothing may end up in a mounted volume (~/.claude, ~/.codex, ~/.gemini): it would survive the rebuild and
# hide the image's version. Only the human decides about updates; no other recipe or skill calls this.
#
# A failed update leaves the working version in place: what ~/.local/bin holds is replaced by a rename, after
# the new program has reported the expected version. A rename doesn't disturb a running program.
# `claude install` changes its link itself, so there the version is checked afterwards.
#
# Usage:
#   bash ./scripts/update-cli.sh                                           (list the versions, change nothing)
#   bash ./scripts/update-cli.sh <claude|codex|agy|herdr> [<X.Y.Z>|latest]
set -euo pipefail

CLIS=(claude codex agy herdr)
VOLUMES=("${HOME}/.claude" "${HOME}/.codex" "${HOME}/.gemini")
BIN="${HOME}/.local/bin"
CODEX_STORE="${HOME}/.local/share/agentic-cli/codex"
CLI_VERSIONS_FILE="${CLI_VERSIONS_FILE:-/etc/agentic-work/cli-versions}"   # overridable for tests
AGY_REPO=google-antigravity/antigravity-cli
HERDR_REPO=herdrdev/herdr

CLI=""
BEFORE=""   # the installed version, once it is known

die() {
  printf 'ERROR: %s\n' "$@" >&2
  if [ -n "${BEFORE}" ] && [ "${BEFORE}" != unknown ]; then
    echo "       ${CLI} ${BEFORE} stays in place." >&2
  fi
  exit 1
}

is_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# version_of <program>: the version it reports, with any suffix. Fails if the program doesn't start.
version_of() {
  local out
  out="$(timeout 60 "$1" --version </dev/null 2>/dev/null)" || return 1
  grep -oE '[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*' <<<"${out}" | head -n 1
}

fetch() {
  curl -fsSL --proto '=https' --connect-timeout 15 "$@"
}

# latest_version <cli>: asks the vendor. Fails unless the answer is a plain X.Y.Z.
latest_version() {
  local version
  case "$1" in
    claude) version="$(fetch --max-time 20 https://downloads.claude.ai/claude-code-releases/latest)" ;;
    codex)  version="$(timeout 20 npm view @openai/codex version)" ;;
    agy)    version="$(fetch --max-time 20 "https://api.github.com/repos/${AGY_REPO}/releases/latest" | jq -r .tag_name)" ;;
    herdr)  version="$(fetch --max-time 20 https://herdr.dev/latest.json | jq -r .version)" ;;
  esac || return 1
  is_version "${version}" || return 1
  printf '%s\n' "${version}"
}

# or_unknown <command>...: its output, or `unknown` if it fails or prints nothing
or_unknown() {
  local out
  out="$("$@" 2>/dev/null)" || out=""
  printf '%s\n' "${out:-unknown}"
}

image_version() {
  awk -v cli="$1" '$1 == cli { print $2 }' "${CLI_VERSIONS_FILE}"
}

list_versions() {
  local cli
  for cli in "${CLIS[@]}"; do
    or_unknown latest_version "${cli}" >"${TMP}/${cli}" &
  done
  wait
  printf '%-8s %-12s %-12s %s\n' CLI INSTALLED IMAGE LATEST
  for cli in "${CLIS[@]}"; do
    printf '%-8s %-12s %-12s %s\n' "${cli}" "$(or_unknown version_of "${cli}")" \
      "$(or_unknown image_version "${cli}")" "$(cat "${TMP}/${cli}")"
  done
}

# require_no_herdr_server: a running server keeps its old version, while the agents' `herdr` calls would come
# from the new one. The exit code is 0 in both cases, so only the answer counts.
require_no_herdr_server() {
  local state
  state="$(timeout 20 herdr status server </dev/null 2>/dev/null | sed -n 's/^status: *//p')" || state=""
  case "${state}" in
    "not running") ;;
    running) die "A Herdr server is running. Stop it with 'just herdr-stop' (this ends the agents' conversations), then try again." ;;
    *) die "Could not read from 'herdr status server' whether a Herdr server is running. Stop it with 'just herdr-stop', then try again." ;;
  esac
}

# refuse_volume <path>: stop if it resolves into a mounted volume
refuse_volume() {
  local path volume
  path="$(realpath -m -- "$1")"
  for volume in "${VOLUMES[@]}"; do
    case "${path}/" in
      "$(realpath -m -- "${volume}")"/*)
        die "$1 is in the mounted volume ${volume}. It would survive a rebuild and hide the image's version." ;;
    esac
  done
}

# expect_version <program> <version>
expect_version() {
  local reported
  reported="$(version_of "$1")" || die "The new ${CLI} $2 doesn't start."
  [ "${reported}" = "$2" ] || die "The new ${CLI} reports version '${reported}' instead of $2."
}

# download_release <repo> <tag> <file>: into ${TMP}, checked against the SHA-256 from GitHub's API
download_release() {
  local repo="$1" tag="$2" file="$3" release digest
  release="$(fetch --max-time 60 "https://api.github.com/repos/${repo}/releases/tags/${tag}")" \
    || die "Could not read the release ${tag} of ${repo} from GitHub."
  digest="$(jq -r --arg file "${file}" '.assets[] | select(.name == $file) | .digest' <<<"${release}")" || digest=""
  [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]] || die "GitHub names no SHA-256 checksum for ${file} in the release ${tag} of ${repo}."
  echo "==> Downloading ${file} (${tag})..."
  fetch --speed-limit 1000 --speed-time 60 -o "${TMP}/${file}" \
    "https://github.com/${repo}/releases/download/${tag}/${file}" || die "Could not download ${file}."
  echo "${digest#sha256:}  ${TMP}/${file}" | sha256sum -c --status - || die "${file} has the wrong checksum."
}

# replace_program <new program>: put it into ~/.local/bin under the CLI's name
replace_program() {
  mv -fT "$1" "${BIN}/${CLI}" || die "Could not replace ${BIN}/${CLI}."
}

# for_machine <x86_64 name> <aarch64 name>
for_machine() {
  local machine
  machine="$(uname -m)"
  case "${machine}" in
    x86_64) echo "$1" ;;
    aarch64 | arm64) echo "$2" ;;
    *) die "There is no ${CLI} for this machine (${machine})." ;;
  esac
}

install_agy() {
  local version="$1" file
  refuse_volume "${BIN}"
  file="agy_cli_linux_$(for_machine x64 arm64).tar.gz"
  download_release "${AGY_REPO}" "${version}" "${file}"
  tar -xzf "${TMP}/${file}" -C "${TMP}" antigravity || die "${file} holds no program 'antigravity'."
  chmod 0755 "${TMP}/antigravity"
  expect_version "${TMP}/antigravity" "${version}"
  replace_program "${TMP}/antigravity"
}

install_herdr() {
  local version="$1" file integration
  refuse_volume "${BIN}"
  file="herdr-linux-$(for_machine x86_64 aarch64)"
  download_release "${HERDR_REPO}" "v${version}" "${file}"
  chmod 0755 "${TMP}/${file}"
  expect_version "${TMP}/${file}" "${version}"
  require_no_herdr_server   # again: one may have started during the download
  replace_program "${TMP}/${file}"
  # As agent-container-init does, because the integrations belong to a Herdr version.
  for integration in antigravity-cli claude codex; do
    herdr integration install "${integration}" >/dev/null 2>&1 \
      || echo "WARNING: 'herdr integration install ${integration}' failed; run it yourself." >&2
  done
}

# Each version has a folder of its own, because `dev` can't write the image's copy in /usr/bin. The link in
# ~/.local/bin comes first in PATH and hides that copy.
install_codex() {
  local version="$1" folder="${CODEX_STORE}/$1"
  refuse_volume "${BIN}"
  refuse_volume "${folder}"
  if [ "$(version_of "${folder}/bin/codex")" != "${version}" ]; then
    echo "==> Installing @openai/codex@${version} with npm..."
    npm install -g --no-audit --no-fund --prefix "${TMP}/codex" "@openai/codex@${version}" \
      || die "npm could not install @openai/codex@${version}."
    expect_version "${TMP}/codex/bin/codex" "${version}"
    mkdir -p "${CODEX_STORE}"
    rm -rf "${folder}"   # doesn't work, see above
    mv -T "${TMP}/codex" "${folder}" || die "Could not move the new version to ${folder}."
    expect_version "${folder}/bin/codex" "${version}"
  fi
  ln -s "${folder}/bin/codex" "${TMP}/codex-link"
  replace_program "${TMP}/codex-link"
}

install_claude() {
  local version="$1" problem=""
  cp -a "${BIN}/claude" "${TMP}/claude" 2>/dev/null || die "${BIN}/claude is missing, so it can't install another version."
  if ! claude install "${version}"; then
    problem="'claude install ${version}' failed."
  # In a subshell, so that die() only prints and the old link comes back first.
  elif ! problem="$( (expect_version "${BIN}/claude" "${version}"; refuse_volume "${BIN}/claude") 2>&1)"; then
    problem="$(sed -n 's/^ERROR: //p' <<<"${problem}")"
  fi
  if [ -n "${problem}" ]; then
    mv -fT "${TMP}/claude" "${BIN}/claude"
    if [ "$(version_of "${BIN}/claude")" != "${BEFORE}" ]; then
      problem+=" The old claude ${BEFORE} no longer starts either; a rebuild of the container brings it back."
      BEFORE=""
    fi
    die "${problem}"
  fi
}

# notes <path before>: what the human has to do or know after the change
notes() {
  if [ "${CLI}" = herdr ]; then
    echo "    Start the workspace again with 'just herdr-start'."
    return 0
  fi
  echo "    A running ${CLI} keeps its old version until you restart it in its pane."
  if [ "$1" != "${BIN}/${CLI}" ]; then
    echo "    A shell that already ran $1 still starts that one: run 'hash -r' there first."
  fi
  case "${CLI}" in
    codex)
      if pgrep -u "$(id -u)" -f 'codex app-server' >/dev/null; then
        echo "    NOTE: Codex's background daemon is running. It does the agent's work and keeps its own version,"
        echo "          so this changed only the CLI."
      fi ;;
    agy)
      if [ "${AGY_UPDATE_SWITCH}" != true ]; then
        echo "    NOTE: agy may soon update itself to the latest version: AGY_CLI_DISABLE_AUTO_UPDATE=true is not set here."
      fi ;;
    claude)
      if [ -z "${CLAUDE_UPDATE_SWITCH}" ]; then
        echo "    NOTE: claude may soon update itself to the latest version: DISABLE_AUTOUPDATER=1 is not set here."
      fi ;;
  esac
}

if [ "${AGENTIC_WORK_CONTAINER:-}" != 1 ]; then
  die "Refusing to run outside an AgenticWork DevContainer (AGENTIC_WORK_CONTAINER=1): this would change the CLIs of your own machine."
fi
if [ "$#" -gt 2 ]; then
  die "Usage: just update-cli [<claude|codex|agy|herdr> [<X.Y.Z>|latest]]"
fi

# No program that this script starts may replace itself.
AGY_UPDATE_SWITCH="${AGY_CLI_DISABLE_AUTO_UPDATE:-}"
CLAUDE_UPDATE_SWITCH="${DISABLE_AUTOUPDATER:-}"
export AGY_CLI_DISABLE_AUTO_UPDATE=true DISABLE_AUTOUPDATER=1
export PATH="${BIN}:${PATH}"

WANTED="${2:-}"
if [ -n "${1:-}${WANTED}" ]; then
  case "${1:-}" in
    claude | codex | agy | herdr) ;;
    *) die "Unknown CLI '${1:-}'. It must be claude, codex, agy or herdr." ;;
  esac
  WANTED="${WANTED:-latest}"
  if [ "${WANTED}" != latest ] && ! is_version "${WANTED}"; then
    die "Invalid version '${WANTED}'. It must be X.Y.Z or latest."
  fi
fi

# On the same filesystem as ~/.local/bin, so that every replacement there is a rename.
mkdir -p "${BIN}"
TMP="$(mktemp -d "${HOME}/.local/.update-cli.XXXXXX")"
trap 'rm -rf "${TMP}"' EXIT

if [ -z "${1:-}" ]; then
  list_versions
  exit 0
fi

CLI="$1"
BEFORE="$(or_unknown version_of "${CLI}")"
PATH_BEFORE="$(type -P "${CLI}" || true)"
if [ "${CLI}" = herdr ]; then
  require_no_herdr_server
fi
if [ "${WANTED}" = latest ]; then
  WANTED="$(latest_version "${CLI}")" || die "Could not find out the latest version of ${CLI}."
fi
if [ "${BEFORE}" = "${WANTED}" ]; then
  echo "==> ${CLI} ${WANTED} is already installed."
  exit 0
fi

"install_${CLI}" "${WANTED}"
echo "==> ${CLI}: ${BEFORE} -> $(version_of "${CLI}")"
notes "${PATH_BEFORE:-${BIN}/${CLI}}"
