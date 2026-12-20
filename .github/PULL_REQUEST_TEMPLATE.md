## Summary

<!-- Briefly describe what this PR changes and why. -->

## Testing

<!-- Describe the tests and manual verification you ran. -->

## Checklist

- [ ] Preserves RingBar's zero-bloat architecture (Pure Objective-C + C on macOS, Pure Java on Android, zero third-party dependencies, no `NSSound` or `CFNetwork`)
- [ ] `make -C macos test` passes and `./scripts/build-macos.sh --universal` stays within `≤ 500 KB` and allowed `otool -L` libraries
- [ ] `./scripts/build-android.sh` passes (`≤ 100 KB` APK, zero idle worker threads)
- [ ] `./scripts/verify-interop.sh` passes (if networking, crypto, or protocol changed)
- [ ] Documentation (`README.md`, `docs/`, `CHANGELOG.md`) updated if user-facing behavior changed
