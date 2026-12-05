#!/usr/bin/env bash
set -euo pipefail

private_docs=$(git ls-files --full-name -- \
  ':(top)docs/' \
  ':(top,exclude,literal)docs/Windows-Unsigned-IPA-Self-Signing.md')

if [[ -n "$private_docs" ]]; then
  printf 'Keep private documentation out of Git. Remove these paths from the index:\n%s\n' "$private_docs" >&2
  exit 1
fi
