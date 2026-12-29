#!/usr/bin/env bash
set -euo pipefail
curl -fsSL https://registry.npmjs.org/@anthropic-ai/claude-code/latest | jq -r '.version'
