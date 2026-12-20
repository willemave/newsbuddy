#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

ios_roots=(
  client/newsly/newsly
  client/newsly/ShareExtension
)

violations=0

check_pattern() {
  local description="$1"
  local pattern="$2"
  shift 2

  if rg -n "$@" "$pattern" "${ios_roots[@]}"; then
    echo "iOS design-token guard failed: $description" >&2
    violations=$((violations + 1))
  fi
}

# 1. Retired font prefixes / duplicate aliases.
check_pattern \
  "retired font token reintroduced (use the unified role scale in DesignTokens.swift)" \
  '\.(terracotta[A-Za-z0-9]+|modalTitle|modalBody|modalSupporting|modalCaption|listTitle|listSubtitle|listCaption|listValue|sectionHeader|chipLabel|editorialMeta|onboardingDisplay|onboardingSubtitle|readerTitle|readerControlLabel|appCallout)\b' \
  --glob '*.swift'

# 2. Fixed 0.5 pt hairlines instead of HairlineRule.
check_pattern \
  "fixed 0.5 pt hairline used instead of HairlineRule" \
  '\.frame\(height:\s*0\.5\)' \
  --glob '*.swift'

# 3. Hand-set numeric cornerRadius / uneven radius literals in SwiftUI views instead of CornerRadius tokens.
check_pattern \
  "numeric cornerRadius literal in SwiftUI view (use CornerRadius.badge / .nestedControl / .control / .card)" \
  '(RoundedRectangle\(\s*cornerRadius:\s*[0-9]|\.glassCard\(\s*cornerRadius:\s*[0-9]|\.cornerRadius\(\s*[0-9]|(top|bottom)(Leading|Trailing)Radius:\s*[0-9])' \
  -U \
  --glob '*.swift' \
  --glob '!*DesignTokens.swift'

# 4. Inline SwiftUI Font.appSans/appSerif(size:) calls outside DesignTokens/LayoutTokens.
check_pattern \
  "inline SwiftUI Font.appSans/appSerif(size:) call (use a role token in DesignTokens.swift)" \
  '(^|[^A-Za-z0-9_])(Font)?\.app(Sans|Serif|SansItalic|SerifItalic)\(size:' \
  --glob '*.swift' \
  --glob '!*DesignTokens.swift' \
  --glob '!*LayoutTokens.swift'

if ((violations > 0)); then
  exit 1
fi

echo "iOS design-token guard OK."
