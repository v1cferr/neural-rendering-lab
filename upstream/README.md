# upstream/

Local, git-ignored checkouts of third-party projects, for reading their code. Builds never
depend on them: the pinned, hashed sources the lab actually builds are in `nix/`.

| Project          | Pinned commit                              | Used by                       |
| ---------------- | ------------------------------------------ | ----------------------------- |
| dlss-nr-on-intel | `f87f19977609743cf7435847a7e6d9fdd3aa1f2e` | `nix/dlss-nr-runtime.nix`     |
| MLX-DLSS         | `06a3e11a8b68817127406ace5c764463543f699b` | shape table only (no weights) |

Re-create:

```bash
git clone https://github.com/Uzbekunknown/dlss-nr-on-intel upstream/dlss-nr-on-intel
git clone https://github.com/iamwavecut/MLX-DLSS upstream/mlx-dlss
git -C upstream/mlx-dlss checkout 06a3e11a8b68817127406ace5c764463543f699b
```
