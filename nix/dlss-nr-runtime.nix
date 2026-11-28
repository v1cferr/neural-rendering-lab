# The XMX runtime of dlss-nr-on-intel (libxmx + SPIR-V kernels + probe), pinned by commit and
# hash, with MLX-DLSS's tensor-shape table beside it. Code only: no NVIDIA binary and no
# weights exist anywhere in this derivation (weights are random at benchmark time).
{
  lib,
  stdenv,
  fetchFromGitHub,
  glslang,
  vulkan-headers,
  vulkan-loader,
}:

let
  rev = "f87f19977609743cf7435847a7e6d9fdd3aa1f2e"; # master, 2026-11-27 (after v0.0.7)
  mlxRev = "06a3e11a8b68817127406ace5c764463543f699b"; # the pin upstream's get_weights.py uses
  mlx-dlss = fetchFromGitHub {
    owner = "iamwavecut";
    repo = "MLX-DLSS";
    rev = mlxRev;
    hash = "sha256-y7C4qT/CwUqGs/boVETNRVp6HtB3n8rLRBe+hX20cQ0=";
  };
in
stdenv.mkDerivation {
  pname = "dlss-nr-runtime";
  version = "0.0.7-unstable-2026-11-27";

  src = fetchFromGitHub {
    owner = "Uzbekunknown";
    repo = "dlss-nr-on-intel";
    inherit rev;
    hash = "sha256-tJMTzJIj/RCoMYaZ1dqpN8LZtD44i1bXrhYczqq3XXE=";
  };

  nativeBuildInputs = [ glslang ];
  buildInputs = [
    vulkan-headers
    vulkan-loader
  ];

  # Only the runtime the benchmarks need; the game layer and the daemon are not built.
  buildPhase = ''
    runHook preBuild
    mkdir -p work
    shaders=$(make -s -p -n 2>/dev/null | sed -n 's/^SHADERS := //p' | head -1)
    make -j''${NIX_BUILD_CORES:-2} CC=$CC \
      work/libxmx.so work/coopmat_probe work/coopmat_bench8.spv work/coopmat_bench16.spv $shaders
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    root=$out/share/dlss-nr-on-intel
    mkdir -p $root
    cp -r src work LICENSE NOTICE $root/
    cp -r ${mlx-dlss} $root/work/mlx-dlss
    echo ${rev} > $root/UPSTREAM_REV
    echo ${mlxRev} > $root/MLX_DLSS_REV
    install -Dm755 work/coopmat_probe $out/bin/nr-coopmat-probe
    runHook postInstall
  '';

  passthru = { inherit rev mlxRev; };

  meta = {
    description = "XMX (cooperative matrix) runtime of dlss-nr-on-intel, for weight-free benchmarks";
    homepage = "https://github.com/Uzbekunknown/dlss-nr-on-intel";
    license = with lib.licenses; [ asl20 ];
    platforms = [ "x86_64-linux" ];
  };
}
