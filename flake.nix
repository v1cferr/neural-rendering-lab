{
  description = "Neural rendering lab: real-time neural post-processing experiments on Intel Arc B580 (Xe2) under Linux";

  inputs = {
    # Same channel as the host (dotfiles), so userspace tools match the system Mesa/loader ABI.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  };

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      packages.${system} = rec {
        coopmat-list = pkgs.callPackage ./nix/coopmat-list.nix { };
        dlss-nr-runtime = pkgs.callPackage ./nix/dlss-nr-runtime.nix { };
        bench-network = pkgs.writeShellApplication {
          name = "bench-network";
          runtimeInputs = [
            (pkgs.python3.withPackages (ps: [ ps.numpy ]))
            pkgs.vulkan-tools
            pkgs.git
            pkgs.procps
          ];
          text = ''
            export NRL_UPSTREAM=${dlss-nr-runtime}/share/dlss-nr-on-intel
            export LD_LIBRARY_PATH=${pkgs.vulkan-loader}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
            exec python3 ${./scripts/bench_network.py} "$@"
          '';
        };
        sample-gpu = pkgs.writeShellApplication {
          name = "sample-gpu";
          runtimeInputs = [ pkgs.python3 ];
          text = ''
            exec python3 ${./scripts/sample_gpu.py} "$@"
          '';
        };
        summarize-run = pkgs.writeShellApplication {
          name = "summarize-run";
          runtimeInputs = [ pkgs.python3 ];
          text = ''
            exec python3 ${./scripts/summarize_run.py} "$@"
          '';
        };
        recording-notify = pkgs.writeShellApplication {
          name = "recording-notify";
          runtimeInputs = with pkgs; [
            libnotify
            procps
            findutils
            gawk
            coreutils
          ];
          text = builtins.readFile ./scripts/recording_notify.sh;
        };
        baseline = pkgs.writeShellApplication {
          name = "baseline";
          runtimeInputs = [
            sample-gpu
            summarize-run
            recording-notify
            diagnose
            pkgs.procps
            pkgs.coreutils
            pkgs.findutils
            pkgs.gnugrep
            pkgs.gnused
            pkgs.gawk
          ];
          # bottles-cli is only a fallback; the dotfiles' launcher entry is used when present.
          text = builtins.readFile ./scripts/baseline.sh;
        };
        diagnose = pkgs.writeShellApplication {
          name = "diagnose";
          runtimeInputs = with pkgs; [
            coopmat-list
            vulkan-tools
            jq
            gawk
            gnused
            gnugrep
            coreutils
            git
          ];
          # bottles-cli, hyprctl and nixos-version come from the host when present: optional probes.
          text = builtins.readFile ./scripts/diagnose.sh;
        };
      };

      apps.${system} = {
        bench-network = {
          type = "app";
          program = "${self.packages.${system}.bench-network}/bin/bench-network";
          meta.description = "Time the DLSS-NR topology on XMX with random weights (no NVIDIA files)";
        };
        sample-gpu = {
          type = "app";
          program = "${self.packages.${system}.sample-gpu}/bin/sample-gpu";
          meta.description = "Rootless xe GPU telemetry (engine busy, VRAM, clock, power) to CSV";
        };
        summarize-run = {
          type = "app";
          program = "${self.packages.${system}.summarize-run}/bin/summarize-run";
          meta.description = "FPS, 1%/0.1% lows and frametime percentiles from a MangoHud log (+ GPU CSV)";
        };
        baseline = {
          type = "app";
          program = "${self.packages.${system}.baseline}/bin/baseline";
          meta.description = "One WoW session via Bottles with per-session MangoHud logging and GPU sampling";
        };
        diagnose = {
          type = "app";
          program = "${self.packages.${system}.diagnose}/bin/diagnose";
          meta.description = "Snapshot the graphics stack (GPU, Vulkan, XMX, Bottles, WoW) as JSON";
        };
      };

      # The Vulkan *driver* is deliberately NOT provided here: the loader keeps using the host's
      # ICDs from /run/opengl-driver, so nothing in this lab replaces the system graphics stack.
      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          # Vulkan userspace
          vulkan-loader
          vulkan-headers
          vulkan-tools
          glslang
          shaderc
          spirv-tools
          # Build
          gcc
          gnumake
          pkg-config
          # Analysis
          (python3.withPackages (
            ps: with ps; [
              numpy
              pillow
            ]
          ))
          jq
          pciutils
          intel-gpu-tools
          markdownlint-cli2
        ];
        shellHook = ''
          export LD_LIBRARY_PATH=${pkgs.vulkan-loader}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
        '';
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
