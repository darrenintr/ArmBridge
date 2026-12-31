#!/bin/bash
set -euo pipefail

directory=$(cd "$(dirname "$0")" && pwd -P)
exec "$directory/enable.sh" --disable "$@"
