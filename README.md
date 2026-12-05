# Citronics Kernel Packaging

Kernel packaging for Citronics boards. This repository builds `.deb` packages from various kernel sources for supported devices.

## Supported Devices

- **FP2**: armhf, `msm8x74-6.12` (`6.12/release` of mlainez/linux-msm8x74, the kernel devices run) and `msm8x74-6.12-rc` (`6.12/rc`); `msm8x74-6.18-rc` (`6.18/rc`) is experimental. The 6.12 configs build the ADSP sensor drivers (accelerometer, gyroscope, magnetometer) as modules.
- **FP3**: arm64 architecture, using `msm8953-6.18` (`6.18/staging` of mlainez/linux-msm8953).

## Repository Structure

- `kernels.conf`: Main configuration file mapping phones to kernel sources, branches, and architectures.
- `configs/`: Contains kernel `.config` templates named after the kernel entries in `kernels.conf`.
- `build-all-kernels.sh`: Main build script.
- `sources/`: Working directory where kernel sources are cloned.
- `output/`: Where the final `.deb` packages are placed.

## Building Kernels

Use `build-all-kernels.sh` to build for a specific phone:

```bash
./build-all-kernels.sh <phone> [kernel-name-filter]
```

Example:
```bash
./build-all-kernels.sh fp2 msm8x74-6.12-rc
```

The script clones the source, applies the configuration, and produces Debian packages in the `output/` directory.

## Releasing

Releases are automatic. The `build-release` workflow runs on a push to master
that changes `configs/`, `kernels.conf` or the build scripts, on a push to a
kernel branch (the fork dispatches it), or by hand. It builds the kernels whose
source or config moved since `build-state.tsv`, tags the next `vX.Y.N`,
publishes the GitHub release with the `.deb` packages and asks
[deb-packages](https://github.com/Citronics/deb-packages) to update the APT
repository.

`./release.sh` on a tagged commit runs the build and release steps by hand. A
new tag must sort above the latest one (after `v3.2.14`: `v3.3`), or apt never
upgrades to it.

### Release channels

Each kernel's component in `kernels.conf` decides where its packages go:

| Component | Kernel release | APT component | Devices get it |
|---|---|---|---|
| `main` | `6.12.120-citronics-lime-fp2-3.2.16` | `main` | yes, through the `linux-image-citronics-lime-<phone>` meta-package (`meta` flag) |
| `rc` | `6.12.120-citronics-lime-fp2-rc-3.3-rc1.2` | `experimental` | only if they add the `experimental` component |
| `experimental` | as built | `experimental` | only if they add the `experimental` component |

The kernel release ends with the package version (`~` becomes `-`), so each
build installs its own package, `/lib/modules` directory and device trees.
A device that falls back to its previous kernel boots it with its own
modules, and `apt full-upgrade` installs the kernel a new meta-package
depends on; apt keeps the kernels of the boot sets and removes older ones on
`apt autoremove`.

Every release builds whichever kernels moved, whatever their component, and
lists each package's APT component in its `components.tsv` asset, which
deb-packages reads. A release without a `main` kernel is published as a
GitHub prerelease.

Promoting a validated rc to release (FP2 6.12):

1. Validate the rc kernel on a device (install it from `experimental`).
   Installing a kernel package, the rc one included, makes it the kernel that
   boots, the one booting before staying as the `previous` label; to go back,
   reinstall the release package
   (`apt install --reinstall linux-image-<release kernel>`).
2. Fast-forward the release branch in the kernel fork:
   `git push origin 6.12/rc:6.12/release` (no force).
3. Tag the next version here, e.g. `git tag v3.3 && git push origin v3.3`.
   Automatic builds then number their tags `v3.3.1`, `v3.3.2`, … and the
   package versions follow (`3.3.1`).
4. Run the `build-release` workflow (or let the fork's push trigger it).

Versions must keep increasing: `3.2~rc3.23 < 3.2 < 3.2.1 < 3.3`.

## Adding a New Kernel Config

1. Add an entry to `kernels.conf` following this format:
   `<phone> <name> <repo_url> <branch> <arch> <component> [meta]`
2. Create a corresponding kernel config file in `configs/<name>.config`.

## Links

- [deb-packages](https://github.com/Citronics/deb-packages): APT repository management — live at `https://citronics.github.io/deb-packages/`.
- [debos-citronics](https://github.com/Citronics/debos-citronics): OS image builder.
