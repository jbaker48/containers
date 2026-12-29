#!/usr/bin/env bash
# Checks a built image: the runner starts, and Chromium launches without installing any packages.
# Needs Node on the host, which is mounted into the container.
set -euo pipefail

image="${1:?usage: $0 <image>}"
node_root="$(dirname "$(dirname "$(readlink -f "$(command -v node)")")")"

docker run --rm "${image}" /home/runner/bin/Runner.Listener --version

docker run --rm -v "${node_root}:/mnt/node:ro" "${image}" bash -euc '
  test "$(id -un)" = runner
  export PATH="/mnt/node/bin:${PATH}"
  version="$1"
  mkdir /tmp/check && cd /tmp/check
  npm init -y >/dev/null
  npm install --silent "playwright@${version}"
  npx playwright install chromium >/dev/null
  node -e "
    require(\"playwright\").chromium.launch().then(async (browser) => {
      console.log(\"Chromium\", browser.version());
      await browser.close();
    });
  "
' _ "$(sed -n 's/^ARG PLAYWRIGHT_VERSION=//p' "$(dirname "$0")/Dockerfile")"
