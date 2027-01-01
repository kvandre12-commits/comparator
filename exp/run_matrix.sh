#!/usr/bin/env bash
# Bounded feed-mode matrix. Env: EXP_ROOT (comparator src), WORK (scratch), RESULTS.
# Requires: lake build done, lean4export+landrun on PATH (or COMPARATOR_* env), python3, sha256sum.
set -u
EXP_ROOT="${EXP_ROOT:?}"; WORK="${WORK:?}"; RESULTS="${RESULTS:?}"
mkdir -p "$WORK" "$RESULTS"
# Poison shim: any lean4export invocation in feed cases fails loudly (proves non-invocation).
mkdir -p "$WORK/poisonbin"
printf '#!/bin/sh\necho "POISONED lean4export invoked: $@" >&2\nexit 99\n' > "$WORK/poisonbin/lean4export"
chmod +x "$WORK/poisonbin/lean4export"
prep_project () { # $1=project $2=dest
  rm -rf "$2"; mkdir -p "$2"
  cp "$EXP_ROOT/tests/projects/$1/Challenge.lean" "$EXP_ROOT/tests/projects/$1/Solution.lean" "$2/"
  ( cd "$2" && printf 'name = "comparatortest"\nversion = "0.1.0"\n\n[[lean_lib]]\nname = "Solution"\n\n[[lean_lib]]\nname = "Challenge"\n' > lakefile.toml && cp "$EXP_ROOT/lean-toolchain" . )
}
export_targets="Quot Quot.mk Quot.lift Quot.ind comm propext Quot.sound Classical.choice Nat.add Nat.sub Nat.mul Nat.pow Nat.gcd Nat.div Nat.mod Nat.beq Nat.ble Nat.land Nat.lor Nat.xor Nat.shiftLeft Nat.shiftRight String.ofList Char.ofNat List eagerReduce Nat String String.mk Char optParam autoParam semiOutParam outParam"
make_exports () { # $1=project $2=outdir ; builds + exports both modules with REAL lean4export
  prep_project "$1" "$2/proj"
  ( cd "$2/proj" && "$EXP_ROOT/.lake/build/bin/comparator" /dev/null >/dev/null 2>&1 || true )
  ( cd "$2/proj" && lake build Challenge Solution > build.log 2>&1 ) || { echo "BUILD FAIL $1"; cat "$2/proj/build.log"; return 1; }
  ( cd "$2/proj" && lake env lean4export Challenge -- $export_targets > "$2/challenge.ndjson" 2> "$2/challenge-export.log" ) || { echo "EXPORT CH FAIL $1"; cat "$2/challenge-export.log"; return 1; }
  ( cd "$2/proj" && lake env lean4export Solution -- $export_targets > "$2/solution.ndjson" 2> "$2/solution-export.log" ) || { echo "EXPORT SOL FAIL $1"; cat "$2/solution-export.log"; return 1; }
  python3 "$EXP_ROOT/exp/make_provenance.py" "$2/proj" "$2/challenge.ndjson" "$2/solution.ndjson" "$2/provenance.json" "$EXP_ROOT/tests/projects/$1/config.json" > "$2/provenance-pretty.json"
}
feed_config () { # $1=baseconfig $2=chfile $3=solfile $4=out ; adds sys.path-free jq-less python merge
  python3 - "$1" "$2" "$3" "$4" << 'PY'
import json,sys,hashlib,pathlib
base=json.loads(pathlib.Path(sys.argv[1]).read_text())
def sha(p): return hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest()
base['challenge_export_file']=sys.argv[2]; base['solution_export_file']=sys.argv[3]
base['challenge_export_sha256']=sha(sys.argv[2]); base['solution_export_sha256']=sha(sys.argv[3])
pathlib.Path(sys.argv[4]).write_text(json.dumps(base,indent=2))
PY
}
run_case () { # $1=name $2=projdir $3=config $4=expect(0|1) $5=poison(0|1)
  name="$1"; local log="$RESULTS/$name.log"
  if [ "$5" = "1" ]; then prefix="env PATH=$WORK/poisonbin:$PATH COMPARATOR_LEAN4EXPORT=$WORK/poisonbin/lean4export"; else prefix=""; fi
  ( cd "$2" && eval "$prefix lake env $EXP_ROOT/.lake/build/bin/comparator $3" > "$log" 2>&1 ); code=$?
  verdict="exit=$code"
  grep -q "Your solution is okay!" "$log" && verdict="$verdict okay=yes" || verdict="$verdict okay=no"
  grep -q "POISONED lean4export invoked" "$log" && verdict="$verdict poisoned=YES" || verdict="$verdict poisoned=no"
  grep -q "FEED-MODE OK" "$log" && verdict="$verdict feed-ok=yes" || verdict="$verdict feed-ok=no"
  echo "$name expect=$4 $verdict" | tee -a "$RESULTS/summary.txt"
}
echo "EXP_ROOT=$EXP_ROOT WORK=$WORK" | tee "$RESULTS/summary.txt"
for P in simple_match simple_mismatch simple_axiom_issue; do
  echo "=== stock $P ==="; prep_project "$P" "$WORK/stock-$P"
  run_case "stock-$P" "$WORK/stock-$P" "$EXP_ROOT/tests/projects/$P/config.json" "$(python3 -c "import json;print(json.load(open('$EXP_ROOT/tests/projects/$P/test.json'))['exit_code'])")" 0
  echo "=== exports $P ==="; make_exports "$P" "$WORK/exp-$P" || continue
  feed_config "$EXP_ROOT/tests/projects/$P/config.json" "$WORK/exp-$P/challenge.ndjson" "$WORK/exp-$P/solution.ndjson" "$WORK/exp-$P/feed-config.json"
  # feed run in a FRESH dir with only exports+config (no sources needed by driver, modules named but not built)
  rm -rf "$WORK/feed-$P"; mkdir -p "$WORK/feed-$P"; cp "$WORK/exp-$P/challenge.ndjson" "$WORK/exp-$P/solution.ndjson" "$WORK/feed-$P/"
  ( cd "$WORK/feed-$P" && printf 'name = "feedtest"\nversion = "0.1.0"\n\n[[lean_lib]]\nname = "Solution"\n\n[[lean_lib]]\nname = "Challenge"\n' > lakefile.toml && cp "$EXP_ROOT/lean-toolchain" . && mkdir -p Challenge Solution && touch Challenge.lean Solution.lean )
  # feed config must reference the copies in feed dir
  feed_config "$EXP_ROOT/tests/projects/$P/config.json" "$WORK/feed-$P/challenge.ndjson" "$WORK/feed-$P/solution.ndjson" "$WORK/feed-$P/feed-config.json"
  run_case "feed-$P" "$WORK/feed-$P" "$WORK/feed-$P/feed-config.json" "$(python3 -c "import json;print(json.load(open('$EXP_ROOT/tests/projects/$P/test.json'))['exit_code'])")" 1
done
echo "=== corrupt/substituted/hash/missing (solution=simple_match exports) ==="
cp -r "$WORK/exp-simple_match" "$WORK/bad-corrupt"; head -c 100000 "$WORK/exp-simple_match/solution.ndjson" > "$WORK/bad-corrupt/solution.ndjson"
cp -r "$WORK/exp-simple_match" "$WORK/bad-subst"; cp "$WORK/exp-simple_mismatch/solution.ndjson" "$WORK/bad-subst/solution.ndjson"
# Tamper-after-pin: config pins ORIGINAL simple_match hashes; files are then corrupted/substituted.
# Expected rejection at sha256 verification (before parse) — the strongest provenance binding.
for B in bad-corrupt bad-subst; do
  rm -rf "$WORK/feed-$B"; mkdir -p "$WORK/feed-$B"; cp "$WORK/exp-simple_match/challenge.ndjson" "$WORK/feed-$B/"
  cp "$WORK/$B/solution.ndjson" "$WORK/feed-$B/solution.ndjson"
  ( cd "$WORK/feed-$B" && printf 'name = "feedtest"\nversion = "0.1.0"\n\n[[lean_lib]]\nname = "Solution"\n\n[[lean_lib]]\nname = "Challenge"\n' > lakefile.toml && cp "$EXP_ROOT/lean-toolchain" . && touch Challenge.lean Solution.lean )
  python3 - "$WORK/exp-simple_match/solution.ndjson" "$WORK/feed-$B/feed-config.json" << 'PYEOF'
import json,sys,hashlib,pathlib
orig_sol=sys.argv[1]; out=sys.argv[2]
base=json.loads(pathlib.Path(sys.argv[1].replace('solution.ndjson','feed-config.json')).read_text()) if pathlib.Path(sys.argv[1].replace('solution.ndjson','feed-config.json')).exists() else None
# simpler: rebuild from simple_match base config with ORIGINAL hashes computed on pristine copies in exp dir
import os
expdir=pathlib.Path(orig_sol).parent
def sha(p): return hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest()
cfg=json.loads((expdir/'feed-config.json').read_text()) if (expdir/'feed-config.json').exists() else {}
# feed-config in exp dir used absolute paths; rewrite to local names keeping ORIGINAL shas
cfg['challenge_export_file']='challenge.ndjson'; cfg['solution_export_file']='solution.ndjson'
cfg['challenge_export_sha256']=sha(expdir/'challenge.ndjson'); cfg['solution_export_sha256']=sha(expdir/'solution.ndjson')
pathlib.Path(out).write_text(json.dumps(cfg,indent=2))
PYEOF
  run_case "feed-$B" "$WORK/feed-$B" "$WORK/feed-$B/feed-config.json" 1 1
done
# Semantic substitution with CORRECT recomputed hash (proves identity/axiom/kernel rejection beyond hash gate):
rm -rf "$WORK/feed-badsubst-semantic"; mkdir -p "$WORK/feed-badsubst-semantic"; cp "$WORK/exp-simple_match/challenge.ndjson" "$WORK/feed-badsubst-semantic/"; cp "$WORK/exp-simple_mismatch/solution.ndjson" "$WORK/feed-badsubst-semantic/solution.ndjson"
( cd "$WORK/feed-badsubst-semantic" && printf 'name = "feedtest"\nversion = "0.1.0"\n\n[[lean_lib]]\nname = "Solution"\n\n[[lean_lib]]\nname = "Challenge"\n' > lakefile.toml && cp "$EXP_ROOT/lean-toolchain" . && touch Challenge.lean Solution.lean )
feed_config "$EXP_ROOT/tests/projects/simple_match/config.json" "$WORK/feed-badsubst-semantic/challenge.ndjson" "$WORK/feed-badsubst-semantic/solution.ndjson" "$WORK/feed-badsubst-semantic/feed-config.json"
run_case "feed-badsubst-semantic" "$WORK/feed-badsubst-semantic" "$WORK/feed-badsubst-semantic/feed-config.json" 1 1
# incorrect hash: valid files, wrong pin
python3 - "$WORK/feed-simple_match/feed-config.json" "$WORK/feed-badhash-config.json" << 'PY'
import json,sys,pathlib
c=json.loads(pathlib.Path(sys.argv[1]).read_text()); c['solution_export_sha256']='0'*64
pathlib.Path(sys.argv[2]).write_text(json.dumps(c,indent=2))
PY
cp "$WORK/feed-badhash-config.json" "$WORK/feed-simple_match/feed-badhash-config.json"
run_case "feed-badhash" "$WORK/feed-simple_match" "$WORK/feed-simple_match/feed-badhash-config.json" 1 1
# missing export: valid config pointing at absent file
python3 - "$WORK/feed-simple_match/feed-config.json" "$WORK/feed-missing-config.json" << 'PY'
import json,sys,pathlib
c=json.loads(pathlib.Path(sys.argv[1]).read_text()); c['solution_export_file']='does-not-exist.ndjson'
pathlib.Path(sys.argv[2]).write_text(json.dumps(c,indent=2))
PY
cp "$WORK/feed-missing-config.json" "$WORK/feed-simple_match/feed-missing-config.json"
run_case "feed-missing" "$WORK/feed-simple_match" "$WORK/feed-simple_match/feed-missing-config.json" 1 1
echo DONE | tee -a "$RESULTS/summary.txt"
cat "$RESULTS/summary.txt"
