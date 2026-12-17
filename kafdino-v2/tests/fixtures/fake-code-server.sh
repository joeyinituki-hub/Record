#!/usr/bin/env bash
set -uo pipefail

state_file="${KAFDINO_FAKE_EXTENSION_STATE:?}"
log_file="${KAFDINO_FAKE_EXTENSION_LOG:?}"

printf '%s\n' "$*" >> "${log_file}"

if [[ " $* " == *" --list-extensions "* ]]; then
  if [[ -f "${state_file}" ]]; then
    printf 'local.codex-switch@0.1.2\n'
  fi
  exit 0
fi

if [[ " $* " == *" --install-extension "* ]]; then
  printf 'installed\n' > "${state_file}"
  exit 0
fi

if [[ " $* " == *" --uninstall-extension "* ]]; then
  rm -f "${state_file}"
  exit 0
fi

printf 'Unexpected fake code-server invocation: %s\n' "$*" >&2
exit 2
