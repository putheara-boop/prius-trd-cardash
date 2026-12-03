# Current native CarDash build — iPad mini 2

## Verified device and profile

Verified 2026-12-03: iPad4,5, iOS 12.5.8. The active app is native
`cardash_main.m`, not `cardash_mini2_arm64.m` or the HTML cockpit variant.

One authoritative compiler command now lives in **build_cardash.sh**:

- On-device compiler: /usr/bin/clang-10 (10.0.0)
- Architecture: arm64
- SDK: /var/mobile/h109-build/sdks/iPhoneOS12.4.sdk
- Explicit minimum iOS: 12.4, matching LC_BUILD_VERSION of the installed binary
- ARC, blocks, O1 and frameworks preserved from the verified build_timing.sh
- Signing: ldid with TRDNetwork.entitlements (wifi.manager-access)
- No application settings, OBD commands, polling or source logic changed

The script checks the current device model and toolchain before compiling.
It does not silently fall back to ARMv7, another SDK or another source variant.

## Windows / USB entry point

Keep the trusted USB SSH tunnel available at 127.0.0.1:22222.

```powershell
python deploy_cardash_only.py --check
python deploy_cardash_only.py
```

The default wrapper uploads the complete listed native-source dependency set,
checks SHA-256 on the iPad, compiles and signs a candidate only. It **does not**
stop, replace or launch the installed app. It resolves the repo from its own
location, rather than a hard-coded Windows project path.

SSH defaults use the existing key under LOCALAPPDATA/Temp/trd-ipad-usb and
the dedicated ~/.ssh/cardash_usb_known_hosts file. Both may be overridden
with --key / --known-hosts; --host / --port are also available.
Host-key checking is required; no keys or credentials are stored in the repo.

Explicit deployment when wanted:

```powershell
python deploy_cardash_only.py --install
python deploy_cardash_only.py --install --launch
```

--launch requires --install. Deployment stages the signed executable before
stopping CarDash, preserves the previous executable at
/var/mobile/h109-build/car-dash/CarDash.previous, then replaces only the
executable. Assets, preferences and runtime data are not copied or reset.
This wrapper is not a whole-suite updater.

## Direct on-device commands

```sh
sh /var/mobile/h109-build/build_cardash.sh --check
sh /var/mobile/h109-build/build_cardash.sh --build-only
sh /var/mobile/h109-build/build_cardash.sh --install
```

For compatibility with the existing operational command, invoking the shell
script without an argument still means --install.

Success markers:
- CARDASH_CHECK_OK: toolchain preflight
- CARDASH_BUILD_ONLY_OK: signed candidate compiled; installed app untouched
- CARDASH_BUILD_OK: executable installed; does not mean a runtime or vehicle test

Candidate: car-dash/CarDash.build.new. The optional CARDASH_BUILD_ROOT override
is for a separate staged build tree using the same device/compiler/SDK profile.

## Source mapping and dependencies

deploy_cardash_only.py defines the exact source-to-device mapping:
cardash_main.m becomes car-dash/main.m; the OBD files retain their names.
Other tracked headers are copied by name.

build-support/cardash contains exact header snapshots recovered from the
working iPad build tree on 2026-12-03. They were missing from the tracked native
target. Their contents were not refactored. CarExtras.h is intentionally
separate from the older root car_extras.h; do not substitute based on spelling.

The uploaded source hash manifest is saved locally under
work/cardash-build/source-manifest.json. It identifies inputs, not bit-for-bit
reproducibility of the signed executable.

## Other scripts and variants

- build_cardash_mini2_ipa.sh builds a different WebKit/IPA source variant on
  macOS. It is **not** the installed native dashboard's entry point.
- build_timing.sh on the iPad is a historical one-off; use build_cardash.sh now.
- deploy_cardash_v19.py, deploy_v20*.py and deploy_all_fast.py are historical
  revision / whole-suite utilities with inline commands. Do not use them for
  this native CarDash-only workflow. They remain unchanged for provenance.
- This workflow deliberately does not deploy H109Viewer, broker, tweaks,
  Info.plist or assets.

## Validation boundary

Compile-only checks prove the selected inputs compile/link/sign with this
toolchain. They do not prove Bluetooth, ECU replies, reverse-camera switching,
audio resume, or timeout recovery in the vehicle. Keep the existing OBD timing
logs and collect an in-car trace before changing timeout or polling.

## Validation on 2026-12-03

- USB preflight and on-device shell syntax checks passed.
- All 17 uploaded inputs passed SHA-256 verification.
- Compile/link/sign completed with CARDASH_BUILD_ONLY_OK.
- Candidate Mach-O verified ARM64, minimum iOS 12.4, SDK 12.4.
- Candidate entitlement matches the installed wifi.manager-access entitlement.
- One existing UIApplicationOpenSettingsURLString address-comparison warning remains; no application source was changed to suppress it.
- Installed executable SHA-256 stayed f1a867db7ff3fafe00c95a228458c00ad0c52102f5866fccb61ab6b9c71392c3, and CarDash PID stayed 62012. No app replacement/restart or in-car test occurred.
