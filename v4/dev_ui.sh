#!/bin/zsh
set -euo pipefail

exec "${0:A:h}/WorkflowEditor/Scripts/run-window-focus-dev.sh" "$@"
