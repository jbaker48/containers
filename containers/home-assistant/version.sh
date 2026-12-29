#!/usr/bin/env bash
set -euo pipefail
curl -fsSL https://raw.githubusercontent.com/home-assistant/version/master/stable.json |
  jq -r '.homeassistant.default'
