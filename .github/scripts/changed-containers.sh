#!/usr/bin/env bash
# Prints "containers=<JSON list>" for the images to build.
#   changed-containers.sh <base>       images changed since <base>; all if the shared build changed
#   changed-containers.sh "" [<name>]  only <name>, or every image when it is blank
set -euo pipefail

base="${1-}"
only="${2-}"
cd "$(git rev-parse --show-toplevel)"

all() {
  find containers -mindepth 2 -maxdepth 2 -name Dockerfile | cut -d/ -f2 | sort
}

if [ -n "${only}" ]; then
  if ! all | grep -Fxq -- "${only}"; then
    echo "No image named '${only}'" >&2
    exit 1
  fi
  names="${only}"
elif [ -z "${base}" ]; then
  names="$(all)"
else
  changed="$(git diff --name-only "${base}" HEAD)"
  if grep -Eq '^\.github/(workflows|scripts)/' <<< "${changed}"; then
    names="$(all)"
  else
    # Joining with all() drops images that the change deleted.
    names="$(comm -12 <(all) <(sed -nE 's|^containers/([^/]+)/.*|\1|p' <<< "${changed}" | sort -u))"
  fi
fi

echo "containers=$(jq -Rnc '[inputs | select(. != "")]' <<< "${names}")"
