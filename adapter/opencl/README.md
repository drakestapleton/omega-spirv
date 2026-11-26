# OpenCL `clCreateProgramWithIL` Adapter Flow

`omega-spirv` emits and verifies **SPIR-V 1.0 OpenCL Kernel** binaries (`Physical64`, `OpenCL` memory model, `CrossWorkgroup` pointer arguments, `ExecutionMode ContractionOff` on contraction-sensitive kernels such as `rmsnorm` and `gemm16`).

## End-to-End Flow

1. **Emit or Translate SPIR-V 1.0 OpenCL IL**
   - Fixed IEEE binary32 compute kernels:
     ```sh
     ./build/emit gemm16 cl > gemm16.cl.spv
     ```
   - Integer scalar OSC IR v1 units (via `omc` IR mode + `irspirv`):
     ```sh
     { printf 'ir\n'; cat om/irspirv/demo.unit.om; } | "$OMC" > demo.ir
     ./build/irspirv < demo.ir > demo.cl.spv
     ```

2. **Fail-Closed Verification & EGP3 Contraction Audit**
   - Validate profile rules (`opencl2.2`: `Capability Addresses`, `Kernel`, `Int64`; forbids Vulkan `NoContraction` decoration):
     ```sh
     ./build/val --target-env opencl2.2 gemm16.cl.spv
     ```
   - Run the pure-Omega proof-carrying optimizer/verifier (`om/spirv_opt.om`) to inspect `ContractionOff`, compute algebraic/cost telemetry, emit an `EGP3` verification certificate, and pass through the strictly verified `.spv` bit-intact:
     ```sh
     ./build/spirv_opt gemm16.cl.spv gemm16.verified.cl.spv gemm16.egp3
     ```
   - Any malformed, truncated, or profile-violating module fails closed (`exit 1`) and produces no output `.spv`.

3. **OpenCL 2.1+ Runtime Loading via `clCreateProgramWithIL`**
   - Load the verified bytes (`gemm16.verified.cl.spv`) directly into an OpenCL 2.1+ context without source-level OpenCL C compilation:
     ```c
     cl_int err = CL_SUCCESS;
     cl_program prog = clCreateProgramWithIL(ctx, spv_bytes, spv_len, &err);
     // Fail closed if err != CL_SUCCESS
     err = clBuildProgram(prog, 1, &device, "-cl-fp32-correctly-rounded-divide-sqrt", NULL, NULL);
     cl_kernel kern = clCreateKernel(prog, "gemm16", &err);
     ```
   - Kernel ABI emitted by `om/spirv/emit.om` (`cl` mode):
     - `vadd`, `vmul`, `vsub`, `vmax`, `gemm16`: `(global float* a, global float* b, global float* c, uint n)`
     - `fsum16`: `(global float* x, global float* o, uint n)`
     - `rmsnorm`: `(global float* x, global float* w, global float* y, uint nrows)`
   - Kernel ABI emitted by `om/irspirv/irspirv.om`:
     - Two `CrossWorkgroup` `ulong*` pointers: inputs buffer and result/status buffer.

4. **Bit-Exact Reference Conformance**
   - Compare device output buffer against `om/spirv/conform.om` (`0 ULP`, exact IEEE binary32 bit-for-bit equality, matching the pinned SHA-256 digests in `om/spirv/intel-opencl.tsv` and `om/spirv/intel-rmsnorm.tsv`).
   - Host-side execution without an OpenCL ICD is provided by the pure-Omega SPIR-V interpreter `om/spirv/run.om`.

## Qualification Status

- **Host CPU SPIR-V emit / validate / execute / conform / `spirv_opt`**: `HOST_VERIFIED` (zero external OpenCL ICD required).
- **Physical OpenCL GPU/ICD execution via `clCreateProgramWithIL`**: `NOT_RUN` in this repository's host gate (requires a target OpenCL 2.1+ device).
