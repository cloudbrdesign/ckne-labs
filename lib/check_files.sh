#!/usr/bin/env bash
# Code as files: every lab keeps what it applies in its own folder, so a lesson can link to the exact file.
#   labs/<module>/<lab>/manifests/NN-<name>.yaml   every manifest the lab applies (NN = order of use)
#   labs/<module>/<lab>/files/...                  every other file a step uses (Helm values, Corefile blocks, configs)
# This checks, for every lab:
#   1. lab.sh has no heredoc (no YAML or config written inline)
#   2. every manifests/... or files/... path lab.sh names exists
#   3. every file in manifests/ and files/ is used by lab.sh and listed in the lab's README; manifests are named NN-<name>.yaml
#   4. every ${PLACEHOLDER} in those files is a variable lab.sh sets (or one from lib/versions.env)
#   5. every manifest is valid YAML once its placeholders are filled (skipped if python3 has no yaml module)
# Usage: bash lib/check_files.sh   (prints each problem; exit 1 if there is any). run-all.sh runs it first.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT" || exit 1
bad=0; nlabs=0; nfiles=0
problem(){ printf 'FAIL  %s: %s\n' "$1" "$2"; bad=$((bad+1)); }
python3 -c 'import yaml' 2>/dev/null && yaml=1 || yaml=0
for lab in labs/*/*/; do
  lab=${lab%/}; sh="$lab/lab.sh"; [ -f "$sh" ] || continue; nlabs=$((nlabs+1))
  for l in $(grep -nE '<<-?[[:space:]]*["'"'"']?[A-Za-z_]' "$sh" | grep -v '<<<' | cut -d: -f1); do problem "$lab" "heredoc left in lab.sh, line $l"; done
  refs=$(grep -oE '(^|[^A-Za-z0-9_/.$-]|\$LAB_DIR/)(manifests|files)/[A-Za-z0-9._/-]*[A-Za-z0-9]' "$sh" | sed -E 's#^.*((manifests|files)/)#\1#' | sort -u)   # not /etc/kubernetes/manifests/...
  for r in $refs; do [ -f "$lab/$r" ] || problem "$lab" "lab.sh names $r, which doesn't exist"; done
  have=$( (cd "$lab" && find manifests files -type f 2>/dev/null) | sort)
  nn=""
  for f in $have; do
    nfiles=$((nfiles+1))
    printf '%s\n' "$refs" | grep -qxF "$f" || problem "$lab" "$f is not used by lab.sh"
    grep -qF "$f" "$lab/README.md" 2>/dev/null || problem "$lab" "$f is not listed in README.md (Files table)"
    case "$f" in
      manifests/*) b=${f#manifests/}
        [[ $b =~ ^([0-9][0-9])-[a-z0-9][a-z0-9.-]*\.yaml$ ]] || { problem "$lab" "$f: manifests are named NN-<name>.yaml"; continue; }
        nn="$nn ${BASH_REMATCH[1]}" ;;
    esac
    for v in $(grep -oE '\$\{[A-Z][A-Z0-9_]*\}' "$lab/$f" | tr -d '${}' | sort -u); do
      grep -qE "(^|[^A-Za-z0-9_])$v=|local [^;]*\b$v\b|for $v in" "$sh" || grep -q "^$v=" lib/versions.env ||
        problem "$lab" "$f uses \${$v}, which lab.sh never sets"
    done
    if [ "$yaml" = 1 ] && [[ $f == manifests/* || $f == *.yaml ]]; then
      sed -E 's/\$\{[A-Z][A-Z0-9_]*\}/x1/g' "$lab/$f" | python3 -c 'import sys,yaml; list(yaml.safe_load_all(sys.stdin))' 2>/dev/null ||
        problem "$lab" "$f is not valid YAML"
    fi
  done
  want=1; for n in $(printf '%s\n' $nn | sort -n); do
    [ "$((10#$n))" = "$want" ] || { problem "$lab" "manifest numbers should run 01, 02, ... without gaps (found ${nn# })"; break; }; want=$((want+1)); done
done
[ "$yaml" = 1 ] || echo "note: python3 has no yaml module, so YAML syntax was not checked"
if [ "$bad" = 0 ]; then echo "code-as-files check: OK ($nlabs labs, $nfiles files)"; else echo "code-as-files check: $bad problem(s)"; exit 1; fi
