#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ide="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$ide/sdk}"
export JAVA_HOME="${JAVA_HOME:-$ide/jbr/Contents/Home}"
export PATH="$ide/tools/node/bin:$ide/tools/ohpm/bin:$JAVA_HOME/bin:$PATH"
exec "${HVIGORW:-$ide/tools/hvigor/bin/hvigorw}" --mode module -p product=default \
  -p module=entry@default -p "buildMode=${BUILD_MODE:-debug}" assembleHap --no-daemon "$@"
