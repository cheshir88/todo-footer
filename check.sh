#!/usr/bin/env bash
# check.sh — type-check todo-footer.ts against the installed Pi runtime.
#
# Finds the Pi package (npm global or managed install), maps its sub-deps via
# a temporary tsconfig and runs tsc. Exits non-zero on any TypeScript error.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$SCRIPT_DIR/todo-footer.ts"

if [[ ! -f "$SRC" ]]; then
	echo "✗ source not found: $SRC" >&2
	exit 1
fi

# Locate the Pi package to type-check against. Two installation layouts:
#  - npm global:      <npm root -g>/@earendil-works/pi-coding-agent
#  - managed install: <root>/releases/<current-version>/node_modules/@earendil-works/pi-coding-agent
#    where <root> is $PI_MANAGED_INSTALL_ROOT (set by the managed launcher) or
#    ~/.pi/agent/install — the layout created by `curl -fsSL https://pi.dev/install.sh | sh`.
# The candidate whose version equals `pi --version` wins, so a leftover npm copy
# never shadows the Pi that actually runs the extension. Without a match: npm
# global first, then managed install.
ACTIVE_VERSION="$(pi --version 2>/dev/null || true)"
NPM_ROOT="$(npm root -g 2>/dev/null || true)"
NPM_PI="$NPM_ROOT/@earendil-works/pi-coding-agent"
MANAGED_ROOT="${PI_MANAGED_INSTALL_ROOT:-$HOME/.pi/agent/install}"
MANAGED_PI=""
if [[ -r "$MANAGED_ROOT/current-version" ]]; then
	IFS= read -r MANAGED_VERSION < "$MANAGED_ROOT/current-version" || true
	MANAGED_PI="$MANAGED_ROOT/releases/$MANAGED_VERSION/node_modules/@earendil-works/pi-coding-agent"
fi

PI="" PI_KIND="" PI_VERSION=""
remember_candidate() { # $1 = kind, $2 = package dir
	local version
	[[ -f "$2/dist/index.d.ts" ]] || return 0
	version="$(node -p 'require(process.argv[1]).version' "$2/package.json" 2>/dev/null || true)"
	if [[ -z "$PI" || ( -n "$ACTIVE_VERSION" && "$version" == "$ACTIVE_VERSION" && "$PI_VERSION" != "$ACTIVE_VERSION" ) ]]; then
		PI="$2" PI_KIND="$1" PI_VERSION="$version"
	fi
}
remember_candidate "npm global" "$NPM_PI"
remember_candidate "managed install" "$MANAGED_PI"

if [[ -z "$PI" ]]; then
	echo "✗ Pi package not found. Looked in:" >&2
	echo "  ${NPM_ROOT:-<npm root -g>}/@earendil-works/pi-coding-agent  (npm global)" >&2
	echo "  $MANAGED_ROOT/releases/<version>/node_modules/@earendil-works/pi-coding-agent  (managed install)" >&2
	echo "  is Pi installed?" >&2
	exit 1
fi
# Physical path: the managed launcher may pass one with ".." segments.
PI="$(cd "$PI" && pwd -P)"
if [[ -n "$ACTIVE_VERSION" && "$PI_VERSION" != "$ACTIVE_VERSION" ]]; then
	echo "⚠ pi --version reports $ACTIVE_VERSION, but type-checking against $PI_VERSION at $PI" >&2
fi

# Sub-dependencies sit either nested under the Pi package (npm global) or
# hoisted into the node_modules directory that contains it (managed install).
dep_types() { # $1 = package, $2 = type entry file inside it
	local nested="$PI/node_modules/$1/$2" dir
	if [[ -f "$nested" ]]; then
		echo "$nested"
		return 0
	fi
	dir="$PI"
	while [[ "$(basename "$dir")" != node_modules && "$dir" != / ]]; do dir="$(dirname "$dir")"; done
	if [[ "$(basename "$dir")" == node_modules && -f "$dir/$1/$2" ]]; then
		echo "$dir/$1/$2"
		return 0
	fi
	echo "✗ $1/$2 not found under or next to $PI" >&2
	return 1
}
PI_AI="$(dep_types "@earendil-works/pi-ai" dist/index.d.ts)"
PI_TUI="$(dep_types "@earendil-works/pi-tui" dist/index.d.ts)"
TYPEBOX="$(dep_types typebox build/index.d.mts)"

TS_BIN="$(npx --no-install tsc 2>/dev/null && echo npx_tsc || true)"
TSCFG="$(mktemp --suffix=.json)"
trap 'rm -f "$TSCFG"' EXIT

cat > "$TSCFG" <<EOF
{
  "compilerOptions": {
    "strict": true, "noEmit": true, "moduleResolution": "bundler",
    "module": "ESNext", "target": "ES2022", "lib": ["ES2022"],
    "types": [], "skipLibCheck": true,
    "paths": {
      "@earendil-works/pi-coding-agent": ["$PI/dist/index.d.ts"],
      "@earendil-works/pi-ai": ["$PI_AI"],
      "@earendil-works/pi-tui": ["$PI_TUI"],
      "typebox": ["$TYPEBOX"]
    },
    "baseUrl": "$SCRIPT_DIR"
  },
  "files": ["$SRC"]
}
EOF

echo "▸ tsc --strict against $PI_KIND $PI_VERSION ($PI)"
npx -p typescript@5 tsc -p "$TSCFG"
echo "✓ type-check passed"
