#!/usr/bin/env bash
set -euo pipefail
sed -nE 's|^FROM ghcr.io/falcondev-oss/actions-runner:([0-9.]+)@.*|\1|p' "$(dirname "$0")/Dockerfile"
