#!/bin/sh
# Map `serve` to the OpenHarmony runtime server; delegate other commands to the CLI.
set -e
root="${ORCA_ROOT:?ORCA_ROOT is not set}"
case "${1:-}" in
  serve)
    shift
    exec node "$root/orcad/orcad-server.js" --bind 127.0.0.1 --web-client-root "$root/orcad/web" "$@"
    ;;
esac
exec node "$root/orcad/out/cli/index.js" "$@"
