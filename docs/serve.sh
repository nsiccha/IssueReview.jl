#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Build once with kb-docs-build before starting a managed development preview.
test -f docs/build/.documenter/.vitepress/config.mts
: "${KB_SERVICE_PORT:?The managed service must provide its listener port}"

# kb-resolve: docs
exec julia --startup-file=no --project=docs -e '
    using DocumenterVitepress
    cd("docs") do
        run(`$(DocumenterVitepress.npm_cmd()) run docs:dev -- --host 127.0.0.1 --port $(ENV["KB_SERVICE_PORT"]) --strictPort`)
    end
'
