# Releasing 10bucks

Use `MAJOR.MINOR.PATCH`, starting at `0.1.0` for the rewritten engine.
During `0.x` development, bump the patch for fixes and the minor for new features
or incompatible config changes. Git tags prefix the version with `v`.

## Release checklist

1. Select the next version and update `VERSION`.
2. Update `Tenbucks.version` in `10bucks.spoon/init.lua` to exactly the same
   value. The packaging script rejects a mismatch.
3. Move the completed changes from `Unreleased` into a dated section in
   `CHANGELOG.md`.
4. On Apple Silicon macOS 26 with Xcode Command Line Tools, Lua and Hammerspoon
   1.1.1 in `/Applications`, run the checks and build the archive. Packaging
   compiles both native modules in a temporary copy, ignoring local builds:

   ```sh
   lua tests/run.lua
   ./scripts/package-spoon.sh
   ```

   The artifact is `dist/10bucks.spoon.zip`. It contains the top-level
   `10bucks.spoon/` directory required by Hammerspoon.
5. Commit and push the release preparation commit to `master`.
6. Create and push an annotated tag that exactly matches `VERSION`:

   ```sh
   git tag -a "v$(tr -d '[:space:]' < VERSION)" -m "10bucks $(tr -d '[:space:]' < VERSION)"
   git push origin "v$(tr -d '[:space:]' < VERSION)"
   ```

Pushing that tag starts the `Release Spoon` GitHub Actions workflow. It checks
that the tag and `VERSION` agree, builds and validates the archive, then creates
the GitHub Release with `10bucks.spoon.zip` attached. Do not create the GitHub Release manually.

For user instructions, see [Install from a release ZIP](../README.md#install-from-a-release-zip) or [Upgrade](../README.md#upgrade). Both procedures require Hammerspoon to be fully quit before replacing the Spoon.
