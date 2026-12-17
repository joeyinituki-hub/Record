#!/bin/sh
set -eu

printf '%s\n' "$*" >> "${KAFDINO_FAKE_NOTIFY_LOG:?}"
