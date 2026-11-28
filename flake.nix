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

      apps.${system}.diagnose = {
        type = "app";
        program = "${self.packages.${system}.diagnose}/bin/diagnose";
        meta.description = "Snapshot the graphics stack (GPU, Vulkan, XMX, Bottles, WoW) as JSON";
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
          (python3.withPackages (ps: with ps; [ numpy pillow ]))
          jq
          pciutils
          intel-gpu-tools
          markdownlint-cli2
        ];
        shellHook = ''
          export LD_LIBRARY_PATH=${pkgs.vulkan-loader}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
        '';
      };

      formatter.${system} = pkgs.nixfmt-rfc-style;
    };
}
