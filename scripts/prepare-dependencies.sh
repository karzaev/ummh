#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift package --force-resolved-versions resolve
