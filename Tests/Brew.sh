#!/bin/bash
set -euo pipefail

directory=$(cd "$(dirname "$0")" && pwd -P)
exec /usr/bin/python3 -I "$directory/Brew.py"
