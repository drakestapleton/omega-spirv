# omega-spirv

Universal proof-carrying **Vulkan (`GLCompute`, SPIR-V 1.3)** and **OpenCL (`Kernel`, SPIR-V 1.0)** SPIR-V optimizer, validator, bit-exact IEEE binary32 executor, and Helix `EGP2`/`EGP3` e-graph engine — implemented in **pure seeded Omega (OM-2)** with zero C/C++/Rust/LLVM/SPIRV-Tools runtime dependencies.

Built with the pinned seeded Omega compiler from [`drakestapleton/omega-mv`](https://github.com/drakestapleton/omega-mv) (`OMEGA_CORE.lock`).

## Qualification Status

Host CPU verification is strictly separated from physical GPU silicon qualification:

| Component | Target / Surface | Status | Evidence / Gate |
| --- | --- | --- | --- |
| Seeded `omc` compiler integrity | `OMEGA_CORE.lock` SHA-256 pin | `HOST_VERIFIED` | `sh gate.sh` (Stage 1) |
| Deterministic 2x compilation (8 pure-Omega tools) | AArch64 static ELF + `target x86linux` (`spirv_opt`) | `HOST_VERIFIED` | `sh gate.sh` (Stage 2, bit-identical `cmp`) |
| SPIR-V 1.3 Vulkan `GLCompute` & SPIR-V 1.0 OpenCL `Kernel` pipeline (`vadd`, `vmul`, `vsub`, `vmax`, `fsum16`, `rmsnorm`, `gemm16`) | Pure-Omega `emit` → `val` → `run` → `conform` (0 ULP bit-exact) + negative mutant control | `HOST_VERIFIED` | `sh gate.sh` (Stage 3, 14 kernel-env pairs + mutant) |
| OSC IR v1 → SPIR-V 1.0 OpenCL translator (`irspirv.om` + `demo.unit.om`) | Deterministic `.spv` emission from `omc` IR | `HOST_VERIFIED` | `sh gate.sh` (Stage 4) |
| Helix `EGP2` equality-saturation e-graph optimizer + standalone dual-checker | Structural proof replay, GB10 cost reduction, 12 concrete eval checks, 2/2 negative controls, 4/4 `uor-gpu` launch-gate antibodies | `HOST_VERIFIED` | `sh gate.sh` (Stage 5) |
| Proof-carrying `spirv_opt.om` (`NoContraction` / `ContractionOff` guard + `EGP3` summary & cert) | Both AArch64 and native `x86_64` (`target x86linux`), bit-intact passthrough, fail-closed on truncated/corrupt `.spv` | `HOST_VERIFIED` | `sh gate.sh` (Stage 6) |
| Physical Vulkan / OpenCL GPU silicon execution (`VK_LAYER_OMEGA_spirv`, `clCreateProgramWithIL`) | Physical GPU hardware | `NOT_RUN` | No physical GPU claimed by host gate |

## Architecture

- **`om/spirv/`** — Pure seeded-Omega SPIR-V compute suite imported from `omega-mv/gpu/spirv/`:
  - `emit.om`: Emits SPIR-V 1.3 Vulkan (`GLCompute`, `Logical GLSL450`, `NoContraction` decoration `42`) and SPIR-V 1.0 OpenCL (`Kernel`, `Physical64`, `ExecutionMode ContractionOff` `31`) binaries for `vadd`, `vmul`, `vsub`, `vmax`, `fsum16`, `rmsnorm`, and `gemm16`, plus negative-control mutants.
  - `val.om`: Pure-Omega SPIR-V binary validator checking header, framing, profile capabilities (`opencl2.2` vs `vulkan1.1`), SSA ID uniqueness/bounds, entry point, and CFG block closure.
  - `run.om`: Pure-Omega SPIR-V compute binary executor with exact IEEE binary32 arithmetic (0 ULP, no FMA contraction).
  - `conform.om`: Bit-exact IEEE binary32 reference input generator and SHA-256 verifier (`0 ULP` tolerance).
  - `intel-opencl.tsv`, `intel-rmsnorm.tsv`: Reference SHA-256 expectations for `vadd`, `fsum16`, `gemm16`, and `rmsnorm`.
- **`om/irspirv/`** — Pure seeded-Omega OSC IR v1 → SPIR-V 1.0 OpenCL translator (`irspirv.om`) and unit (`demo.unit.om`) imported from `omega-mv/seed/spirv/`.
- **`om/helix/`** — Verified equality-saturation e-graph optimizer (`egraph_opt.om`) and zero-shared-code structural dual-checker trust anchor (`dual_checker.om`) imported from `omega-mv/seed/helix/`.
- **`om/spirv_opt.om`** — Pure seeded-Omega proof-carrying SPIR-V verifier, contraction-policy guard, algebraic/cost analyzer, and `EGP3`-compatible verification summary/certificate emitter. Compiles identically for both AArch64 and `target x86linux`, refuses malformed/corrupt SPIR-V fail-closed without emitting output, and preserves verified modules bit-intact when `NoContraction` or `ContractionOff` forbids FMA contraction.
- **`adapter/vulkan/VK_LAYER_OMEGA_spirv.json`** — Khronos Vulkan `1.2.0` implicit layer manifest for `VK_LAYER_OMEGA_spirv`.
- **`adapter/opencl/README.md`** — Documentation for loading verified SPIR-V 1.0 OpenCL modules via `clCreateProgramWithIL`.

## Running the Gate

Requires a checkout of `omega-mv` (default `../omega-mv`, or set `OMC=/path/to/omc`) on Linux `aarch64` (native) or Linux `x86_64` (with `qemu-aarch64-static`; `target x86linux` binaries run natively on `x86_64`).

```sh
sh gate.sh
```

A successful run ends with `OMEGA-SPIRV GATE PASS` and exits `0`. Any hash mismatch, nondeterminism, validation failure, conformance mismatch, or missed negative control fails closed with a non-zero exit status.

## License

Apache License 2.0 — see [`LICENSE`](LICENSE).
