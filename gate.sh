#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# gate.sh: Fail-closed host verification gate for omega-spirv.
# Auto-detects x86_64 (runs AArch64 binaries via qemu-aarch64-static, x86linux natively)
# vs native aarch64. Never claims physical GPU silicon qualification.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
cd "$ROOT"

say()  { printf '%s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# --- Load OMEGA_CORE.lock ---
[ -f "$ROOT/OMEGA_CORE.lock" ] || fail "OMEGA_CORE.lock missing"
# shellcheck disable=SC1091
. "$ROOT/OMEGA_CORE.lock"
[ -n "${OMC_SHA256:-}" ] || fail "OMC_SHA256 missing in OMEGA_CORE.lock"
[ -n "${OMC_RELPATH:-}" ] || fail "OMC_RELPATH missing in OMEGA_CORE.lock"

OMC="${OMC:-$ROOT/../omega-mv/$OMC_RELPATH}"
[ -f "$OMC" ] || fail "seeded omc not found at $OMC (set OMC=/path/to/seed/out/omc)"

# --- Auto-detect host architecture ---
ARCH=$(uname -m)
RUN_A64=""
RUN_X86=""
CAN_RUN_X86=0
case "$ARCH" in
  aarch64)
    RUN_A64=""
    if command -v qemu-x86_64-static >/dev/null 2>&1; then
      RUN_X86="qemu-x86_64-static"
      CAN_RUN_X86=1
    elif command -v qemu-x86_64 >/dev/null 2>&1; then
      RUN_X86="qemu-x86_64"
      CAN_RUN_X86=1
    fi
    ;;
  x86_64)
    command -v qemu-aarch64-static >/dev/null 2>&1 || fail "x86_64 host requires qemu-aarch64-static"
    RUN_A64="qemu-aarch64-static"
    RUN_X86=""
    CAN_RUN_X86=1
    ;;
  *)
    fail "unsupported host architecture: $ARCH"
    ;;
esac

run_a64() {
  if [ -n "$RUN_A64" ]; then
    "$RUN_A64" "$@"
  else
    "$@"
  fi
}

run_x86() {
  if [ -n "$RUN_X86" ]; then
    "$RUN_X86" "$@"
  else
    "$@"
  fi
}

B="$ROOT/build/gate"
rm -rf "$B"
mkdir -p "$B/bin" "$B/spv" "$B/in" "$B/out" "$B/cert"

say "=== OMEGA-SPIRV HOST VERIFICATION GATE (arch=$ARCH) ==="

# ==============================================================================
# Stage 1: Verify pinned seeded omc SHA-256 against OMEGA_CORE.lock
# ==============================================================================
say "[1/7] Verifying seeded omc SHA-256 against OMEGA_CORE.lock..."
ACTUAL_SHA=$(sha256sum "$OMC" | awk '{print $1}')
[ "$ACTUAL_SHA" = "$OMC_SHA256" ] || fail "omc SHA-256 mismatch: got $ACTUAL_SHA expected $OMC_SHA256"
say "  PASS omc sha256=$ACTUAL_SHA (pinned omega-mv=${OMEGA_MV_COMMIT})"

# ==============================================================================
# Stage 2: Deterministic 2x compilation of all 8 pure-Omega tools (+ x86linux)
# ==============================================================================
say "[2/7] Compiling 8 pure-Omega tools 2x deterministically (AArch64) + spirv_opt (target x86linux)..."

compile_2x_a64() {
  src="$1"
  name="$2"
  prefix="${3:-}"
  if [ -n "$prefix" ]; then
    { printf '%s\n' "$prefix"; cat "$src"; } > "$B/bin/$name.src.om"
    in_src="$B/bin/$name.src.om"
  else
    in_src="$src"
  fi
  run_a64 "$OMC" < "$in_src" > "$B/bin/$name.1" 2> "$B/bin/$name.1.err" || fail "compile1 failed for $src: $(cat "$B/bin/$name.1.err")"
  [ ! -s "$B/bin/$name.1.err" ] || fail "compile1 stderr non-empty for $src: $(cat "$B/bin/$name.1.err")"
  run_a64 "$OMC" < "$in_src" > "$B/bin/$name.2" 2> "$B/bin/$name.2.err" || fail "compile2 failed for $src: $(cat "$B/bin/$name.2.err")"
  [ ! -s "$B/bin/$name.2.err" ] || fail "compile2 stderr non-empty for $src"
  cmp "$B/bin/$name.1" "$B/bin/$name.2" || fail "nondeterministic build for $src"
  mv "$B/bin/$name.1" "$B/bin/$name"
  rm -f "$B/bin/$name.2" "$B/bin/$name.1.err" "$B/bin/$name.2.err" "$B/bin/$name.src.om"
  chmod 755 "$B/bin/$name"
  h=$(sha256sum "$B/bin/$name" | awk '{print $1}')
  say "  PASS 2x-det aarch64 $name ($src) sha256=$h"
}

compile_2x_a64 "om/spirv/emit.om"          "emit"
compile_2x_a64 "om/spirv/val.om"           "val"
compile_2x_a64 "om/spirv/run.om"           "run"
compile_2x_a64 "om/spirv/conform.om"       "conform"
compile_2x_a64 "om/irspirv/irspirv.om"     "irspirv"
compile_2x_a64 "om/helix/egraph_opt.om"    "egraph_opt"    "om2"
compile_2x_a64 "om/helix/dual_checker.om"  "dual_checker"  "om2"
compile_2x_a64 "om/spirv_opt.om"           "spirv_opt"

# Cross-compile spirv_opt.om for target x86linux (2x deterministically)
{ printf 'target x86linux\n'; cat "om/spirv_opt.om"; } > "$B/bin/spirv_opt.x86.om"
run_a64 "$OMC" < "$B/bin/spirv_opt.x86.om" > "$B/bin/spirv_opt.x86.1" 2> "$B/bin/spirv_opt.x86.1.err" \
  || fail "x86linux compile1 failed for om/spirv_opt.om"
[ ! -s "$B/bin/spirv_opt.x86.1.err" ] || fail "x86linux compile1 stderr non-empty"
run_a64 "$OMC" < "$B/bin/spirv_opt.x86.om" > "$B/bin/spirv_opt.x86.2" 2> "$B/bin/spirv_opt.x86.2.err" \
  || fail "x86linux compile2 failed for om/spirv_opt.om"
[ ! -s "$B/bin/spirv_opt.x86.2.err" ] || fail "x86linux compile2 stderr non-empty"
cmp "$B/bin/spirv_opt.x86.1" "$B/bin/spirv_opt.x86.2" || fail "nondeterministic x86linux build for om/spirv_opt.om"
mv "$B/bin/spirv_opt.x86.1" "$B/bin/spirv_opt.x86"
rm -f "$B/bin/spirv_opt.x86.2" "$B/bin/spirv_opt.x86.1.err" "$B/bin/spirv_opt.x86.2.err"
chmod 755 "$B/bin/spirv_opt.x86"
h_x86=$(sha256sum "$B/bin/spirv_opt.x86" | awk '{print $1}')
say "  PASS 2x-det x86linux spirv_opt.x86 (om/spirv_opt.om) sha256=$h_x86"

# ==============================================================================
# Stage 3: Full SPIR-V pipeline across all 7 kernels in BOTH cl and vk modes
# ==============================================================================
say "[3/7] Running SPIR-V pipeline (emit -> val -> run -> conform) for 7 kernels x {cl, vk} + negative controls..."

# Reference SHA-256 expectations from om/spirv/intel-opencl.tsv & intel-rmsnorm.tsv
expect_sha_for() {
  case "$1" in
    vadd)    printf '72d0c1b2928779e83518f0b4c7d101d933cf89f210cd4627e138c33c9ce9b6a6' ;;
    fsum16)  printf '6a6de93787e333d506d50996589af3e025c16b9bfc7c9493e1af34578e076290' ;;
    gemm16)  printf 'd1e02b7d8dd06cd84ee45294b0525000cf7c61e6f6fa32bfa81d3719e47a6987' ;;
    rmsnorm) printf '144c89820d5d005af741dfcace8f9882bae481d72f1745aef36b5014cbaadb46' ;;
    *)       printf '' ;;
  esac
}

for k in vadd vmul vsub vmax fsum16 rmsnorm gemm16; do
  nin=2
  nwork=1048576
  nout=1048576
  if [ "$k" = "fsum16" ]; then
    nin=1
    nwork=65536
    nout=65536
  elif [ "$k" = "rmsnorm" ]; then
    nin=2
    nwork=65536
    nout=1048576
  fi

  # Generate reference inputs once per kernel
  if [ "$nin" -eq 1 ]; then
    run_a64 "$B/bin/conform" in "$k" "$B/in/$k.in0.bin" || fail "conform in failed for $k"
  else
    run_a64 "$B/bin/conform" in "$k" "$B/in/$k.in0.bin" "$B/in/$k.in1.bin" || fail "conform in failed for $k"
  fi

  for env in cl vk; do
    spv="$B/spv/$k.$env.spv"
    outbin="$B/out/$k.$env.out.bin"
    if [ "$env" = "cl" ]; then
      tenv="opencl2.2"
    else
      tenv="vulkan1.1"
    fi

    run_a64 "$B/bin/emit" "$k" "$env" > "$spv" || fail "emit $k $env failed"
    run_a64 "$B/bin/val" --target-env "$tenv" "$spv" || fail "val $tenv rejected $spv"

    if [ "$nin" -eq 1 ]; then
      run_a64 "$B/bin/run" "$spv" "$nwork" "$nout" "$outbin" "$B/in/$k.in0.bin" \
        || fail "run $k $env failed"
    else
      run_a64 "$B/bin/run" "$spv" "$nwork" "$nout" "$outbin" "$B/in/$k.in0.bin" "$B/in/$k.in1.bin" \
        || fail "run $k $env failed"
    fi

    cline=$(run_a64 "$B/bin/conform" check "$k" "$outbin") || fail "conform check failed for $k $env"
    case "$cline" in
      *"wrong=0 unwritten=0 first=none"*) ;;
      *) fail "conform mismatch for $k $env: $cline" ;;
    esac

    exsha=$(expect_sha_for "$k")
    if [ -n "$exsha" ]; then
      case "$cline" in
        *"sha256=$exsha"*) ;;
        *) fail "pinned SHA-256 mismatch for $k $env: expected $exsha, got: $cline" ;;
      esac
    fi
    say "  PASS $k [$env/$tenv]: $cline"
  done
done

# Negative control A: emit vadd vk mutant must differ & fail conformance
run_a64 "$B/bin/emit" vadd vk mutant > "$B/spv/vadd.vk.mutant.spv" || fail "emit vadd vk mutant failed"
if cmp -s "$B/spv/vadd.vk.spv" "$B/spv/vadd.vk.mutant.spv"; then
  fail "vadd vk mutant is identical to valid vadd vk"
fi
run_a64 "$B/bin/val" --target-env vulkan1.1 "$B/spv/vadd.vk.mutant.spv" \
  || fail "vadd vk mutant should be syntactically valid SPIR-V"
run_a64 "$B/bin/run" "$B/spv/vadd.vk.mutant.spv" 1048576 1048576 \
  "$B/out/vadd.vk.mutant.out.bin" "$B/in/vadd.in0.bin" "$B/in/vadd.in1.bin" \
  || fail "run on vadd vk mutant failed"
if run_a64 "$B/bin/conform" check vadd "$B/out/vadd.vk.mutant.out.bin" > "$B/out/mutant.chk" 2>&1; then
  fail "BREACH: conform accepted vadd vk mutant!"
fi
say "  PASS NEG-CONTROL vadd vk mutant caught: $(cat "$B/out/mutant.chk")"

# Negative control B: cross-profile rejection (OpenCL under Vulkan & Vulkan under OpenCL)
if run_a64 "$B/bin/val" --target-env vulkan1.1 "$B/spv/gemm16.cl.spv" 2>/dev/null; then
  fail "BREACH: val accepted OpenCL gemm16 under vulkan1.1"
fi
if run_a64 "$B/bin/val" --target-env opencl2.2 "$B/spv/gemm16.vk.spv" 2>/dev/null; then
  fail "BREACH: val accepted Vulkan gemm16 under opencl2.2"
fi
say "  PASS NEG-CONTROL cross-profile rejection (cl!=vk, ContractionOff vs NoContraction)"

# ==============================================================================
# Stage 4: OSC IR v1 -> SPIR-V 1.0 OpenCL (irspirv.om + demo.unit.om)
# ==============================================================================
say "[4/7] Verifying irspirv.om deterministic IR->SPIR-V translation on demo.unit.om..."
{ printf 'ir\n'; cat "om/irspirv/demo.unit.om"; } > "$B/spv/demo.ir.om"
run_a64 "$OMC" < "$B/spv/demo.ir.om" > "$B/spv/demo.ir" || fail "omc IR compile failed for demo.unit.om"
run_a64 "$B/bin/irspirv" < "$B/spv/demo.ir" > "$B/spv/demo.1.spv" 2> "$B/spv/demo.1.err" \
  || fail "irspirv run 1 failed"
[ ! -s "$B/spv/demo.1.err" ] || fail "irspirv run 1 stderr non-empty"
run_a64 "$B/bin/irspirv" < "$B/spv/demo.ir" > "$B/spv/demo.2.spv" 2> "$B/spv/demo.2.err" \
  || fail "irspirv run 2 failed"
[ ! -s "$B/spv/demo.2.err" ] || fail "irspirv run 2 stderr non-empty"
cmp "$B/spv/demo.1.spv" "$B/spv/demo.2.spv" || fail "irspirv nondeterministic on demo.unit.om"
MAGIC_HEX=$(od -An -tx1 -N4 "$B/spv/demo.1.spv" | tr -d ' \n')
[ "$MAGIC_HEX" = "03022307" ] || fail "irspirv bad SPIR-V magic: $MAGIC_HEX"
say "  PASS irspirv demo.unit.om deterministic SPIR-V magic=0x07230203 bytes=$(wc -c < "$B/spv/demo.1.spv")"

# ==============================================================================
# Stage 5: Helix EGP2 equality-saturation e-graph optimizer + dual-checker
# ==============================================================================
say "[5/7] Running Helix EGP2 egraph_opt -> standalone dual_checker (incl. 2 neg controls)..."
run_a64 "$B/bin/egraph_opt" "$B/cert/helix.egp2" > "$B/cert/egraph.log" || fail "egraph_opt failed"
grep -q "EGRAPH PASS kernels=3 all_cost_reduced=1 egp2_structural_cert=1" "$B/cert/egraph.log" \
  || fail "egraph_opt missing PASS marker"
run_a64 "$B/bin/dual_checker" "$B/cert/helix.egp2" > "$B/cert/dual.log" || fail "dual_checker failed"
grep -q "DUAL_CHECK_NEG_1.*KILLED" "$B/cert/dual.log" || fail "dual_checker neg control 1 not killed"
grep -q "DUAL_CHECK_NEG_2.*KILLED" "$B/cert/dual.log" || fail "dual_checker neg control 2 not killed"
grep -q "DUAL_CHECKER PASS egp2_structural_verified=1 neg_controls=2/2 uorgpu_antibodies=4/4" "$B/cert/dual.log" \
  || fail "dual_checker missing PASS marker"
cat "$B/cert/egraph.log"
cat "$B/cert/dual.log"

# ==============================================================================
# Stage 6: Proof-carrying spirv_opt (AArch64 + native x86-64) + fail-closed neg controls
# ==============================================================================
say "[6/7] Running proof-carrying spirv_opt (AArch64 + native x86_64) & fail-closed negative controls..."

verify_spirv_opt_case() {
  label="$1"
  in_spv="$2"
  expect_substr="$3"

  out_a64="$B/out/opt_a64.$label.spv"
  cert_a64="$B/cert/opt_a64.$label.egp3"
  sum_a64=$(run_a64 "$B/bin/spirv_opt" "$in_spv" "$out_a64" "$cert_a64") \
    || fail "spirv_opt (a64) failed on $label"
  cmp "$in_spv" "$out_a64" || fail "spirv_opt (a64) altered bit-exact module $label"
  case "$sum_a64" in
    *"$expect_substr"*"passthrough=bit_exact"*) ;;
    *) fail "spirv_opt (a64) unexpected summary for $label: $sum_a64" ;;
  esac
  cmag=$(od -An -tx1 -N4 "$cert_a64" | tr -d ' \n')
  [ "$cmag" = "45475033" ] || fail "spirv_opt cert bad EGP3 magic: $cmag"

  if [ "$CAN_RUN_X86" -eq 1 ]; then
    out_x86="$B/out/opt_x86.$label.spv"
    cert_x86="$B/cert/opt_x86.$label.egp3"
    sum_x86=$(run_x86 "$B/bin/spirv_opt.x86" "$in_spv" "$out_x86" "$cert_x86") \
      || fail "spirv_opt.x86 failed on $label"
    cmp "$in_spv" "$out_x86" || fail "spirv_opt.x86 altered bit-exact module $label"
    [ "$sum_a64" = "$sum_x86" ] || fail "a64 vs x86linux summary mismatch on $label"
    cmp "$cert_a64" "$cert_x86" || fail "a64 vs x86linux EGP3 cert mismatch on $label"
    say "  PASS spirv_opt [a64 == native x86_64] $label: $sum_x86"
  else
    say "  PASS spirv_opt [a64] $label: $sum_a64"
  fi
}

verify_spirv_opt_case "gemm16_vk"  "$B/spv/gemm16.vk.spv"  "profile=vk ver=1.3"
verify_spirv_opt_case "gemm16_cl"  "$B/spv/gemm16.cl.spv"  "profile=cl ver=1.0"
verify_spirv_opt_case "rmsnorm_cl" "$B/spv/rmsnorm.cl.spv" "guard=ContractionOff"
verify_spirv_opt_case "vadd_vk"    "$B/spv/vadd.vk.spv"    "profile=vk ver=1.3"
verify_spirv_opt_case "vadd_cl"    "$B/spv/vadd.cl.spv"    "profile=cl ver=1.0"

# Explicitly verify NoContraction guard blocked all 16 FMA candidates on gemm16_vk
sum_gvk=$(run_a64 "$B/bin/spirv_opt" "$B/spv/gemm16.vk.spv" "$B/out/gvk_chk.spv")
case "$sum_gvk" in
  *"fma_cand=16 fma_blocked=16"*"guard=NoContraction nocon_decs=32"*"passthrough=bit_exact"*) ;;
  *) fail "gemm16_vk failed NoContraction FMA block assertion: $sum_gvk" ;;
esac

# Negative controls: truncated, corrupt magic, zero-wordcount instruction
head -c 36 "$B/spv/gemm16.vk.spv" > "$B/spv/neg_trunc.spv"
{ printf '\000\000\000\000'; tail -c +5 "$B/spv/gemm16.vk.spv"; } > "$B/spv/neg_magic.spv"
{ head -c 20 "$B/spv/gemm16.vk.spv"; printf '\000\000\000\000'; } > "$B/spv/neg_zero_wc.spv"

for neg in neg_trunc neg_magic neg_zero_wc; do
  if run_a64 "$B/bin/spirv_opt" "$B/spv/$neg.spv" "$B/out/$neg.a64.out.spv" 2>/dev/null; then
    fail "BREACH: spirv_opt (a64) accepted malformed $neg.spv!"
  fi
  [ ! -e "$B/out/$neg.a64.out.spv" ] || fail "BREACH: spirv_opt (a64) wrote output on failed $neg.spv"

  if [ "$CAN_RUN_X86" -eq 1 ]; then
    if run_x86 "$B/bin/spirv_opt.x86" "$B/spv/$neg.spv" "$B/out/$neg.x86.out.spv" 2>/dev/null; then
      fail "BREACH: spirv_opt.x86 accepted malformed $neg.spv!"
    fi
    [ ! -e "$B/out/$neg.x86.out.spv" ] || fail "BREACH: spirv_opt.x86 wrote output on failed $neg.spv"
  fi
  say "  PASS NEG-CONTROL spirv_opt fail-closed on $neg.spv (no output written)"
done

# ==============================================================================
# Stage 7: Validate Vulkan implicit layer manifest JSON
# ==============================================================================
say "[7/7] Validating adapter/vulkan/VK_LAYER_OMEGA_spirv.json..."
python3 - "$ROOT/adapter/vulkan/VK_LAYER_OMEGA_spirv.json" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    doc = json.load(f)
assert doc.get("file_format_version") == "1.2.0", "bad file_format_version"
layer = doc.get("layer", {})
assert layer.get("name") == "VK_LAYER_OMEGA_spirv", "bad layer name"
assert layer.get("type") == "GLOBAL", "bad layer type"
assert "enable_environment" in layer and "disable_environment" in layer, "missing implicit env controls"
print("  PASS VK_LAYER_OMEGA_spirv.json valid Khronos 1.2.0 implicit layer manifest")
PY

say ""
say "OMEGA-SPIRV GATE PASS"
exit 0
