#!/usr/bin/env bash
# Persistent per-project git identity for `dev` (ADR-0011, tpl-010). Run by post-create.sh.
#
# ~/.config/git is a per-project named volume (see devcontainer.json). Git reads its `config` as
# global config in addition to ~/.gitconfig, so the identity survives rebuilds and works without
# VS Code (copyGitConfig off, or attached with `docker exec`). This script:
#   1. seeds user.name / user.email once from a ~/.gitconfig that VS Code copied in, if any;
#   2. rewrites the volume file to hold ONLY user.name and user.email, so nothing else an agent
#      wrote there (credential.helper, core.fsmonitor, aliases, ...) outlives a rebuild;
#   3. warns, without failing container creation, when no complete identity is set.
# It never writes credentials and never touches a repository's .git/config.
set -euo pipefail

unset XDG_CONFIG_HOME   # the volume is mounted at ~/.config/git; git must read it from there
dir="${HOME}/.config/git"
file="${dir}/config"

if [ ! -d "${dir}" ]; then
  echo "==> Git identity: ~/.config/git is not mounted; skipping (see ADR-0011)."
  exit 0
fi

get() { git config --file "$1" --get "$2" 2>/dev/null || true; }

name="$(get "${file}" user.name)"
email="$(get "${file}" user.email)"
seeded=""
if [ -z "${name}" ] && [ -z "${email}" ] && [ -f "${HOME}/.gitconfig" ]; then
  name="$(get "${HOME}/.gitconfig" user.name)"
  email="$(get "${HOME}/.gitconfig" user.email)"
  [ -n "${name}${email}" ] && seeded=" (seeded from ~/.gitconfig)"
fi

# Rewrite atomically with the identity only.
tmp="$(mktemp "${dir}/.config.XXXXXX")"
trap 'rm -f "${tmp}"' EXIT
[ -n "${name}" ] && git config --file "${tmp}" user.name "${name}"
[ -n "${email}" ] && git config --file "${tmp}" user.email "${email}"
chmod 0644 "${tmp}"
mv -f "${tmp}" "${file}"
trap - EXIT

if [ -n "${name}" ] && [ -n "${email}" ]; then
  echo "==> Git identity: ${name} <${email}>, persisted in ~/.config/git/config${seeded}."
else
  echo "WARNING: no complete git identity for this project, so commits (and just handoff /"
  echo "         just record-verdict) will fail. Set it once; it survives rebuilds (ADR-0011):"
  echo "           git config --file ~/.config/git/config user.name \"Your Name\""
  echo "           git config --file ~/.config/git/config user.email \"you@example.com\""
fi
