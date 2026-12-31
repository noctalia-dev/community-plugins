#!/usr/bin/env bash
set -euo pipefail

base=$1
head=$2
paths=$(git diff --name-only --no-renames --diff-filter=A "$base...$head" -- ':(glob)*/plugin.toml' ':(exclude,glob).*/plugin.toml')
while IFS= read -r path; do
  [[ $path =~ ^[a-z0-9][a-z0-9._-]*/plugin\.toml$ ]] || continue
  # An older branch may add a manifest that has since landed on main.
  existing=$(git ls-tree "$base" -- "$path")
  if [[ -z $existing ]]; then
    printf '%s\n' "$path"
  fi
done <<< "$paths"
