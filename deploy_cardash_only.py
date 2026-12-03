"""Sync and build the installed native CarDash target; default is compile-only."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
REMOTE = "/var/mobile/h109-build"
FILES = {
    "cardash_main.m": "main.m",
    "TRDOBDClient.m": "TRDOBDClient.m",
    "TRDOBDClient.h": "TRDOBDClient.h",
    "CarExtrasMethods.h": "CarExtrasMethods.h",
    "TRDTripMethods.h": "TRDTripMethods.h",
    "TRDSettingsMenu.h": "TRDSettingsMenu.h",
    "TRDAutoplayModel.h": "TRDAutoplayModel.h",
    "TRDWelcomeGate.h": "TRDWelcomeGate.h",
    "TRDNetwork.entitlements": "TRDNetwork.entitlements",
}
SUPPORT = ("CarExtras.h", "EQPresets.h", "MeterShared.h", "TRDDriveStatus.h",
           "TRDMini.h", "TRDProcess.h", "TRDTrip.h", "TRDTripView.h")
FILES.update({"build-support/cardash/" + name: name for name in SUPPORT})


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=22222)
    p.add_argument("--key", type=Path, default=Path(os.environ.get("LOCALAPPDATA", "")) /
                   "Temp/trd-ipad-usb/ipad_trd_key")
    p.add_argument("--known-hosts", type=Path, default=Path.home() / ".ssh/cardash_usb_known_hosts")
    p.add_argument("--check", action="store_true", help="preflight only; no upload/build")
    p.add_argument("--install", action="store_true", help="replace binary after successful build")
    p.add_argument("--launch", action="store_true", help="open CarDash after --install")
    args = p.parse_args()
    if args.launch and not args.install:
        p.error("--launch requires --install")
    if args.check and (args.install or args.launch):
        p.error("--check cannot be combined with --install/--launch")
    for path in [args.key, args.known_hosts, ROOT / "build_cardash.sh",
                 *(ROOT / name for name in FILES)]:
        if not path.is_file():
            p.error("missing required file: " + str(path))
    common = ["-o", "ConnectTimeout=5", "-o", "BatchMode=yes",
              "-o", "StrictHostKeyChecking=yes",
              "-o", "UserKnownHostsFile=" + str(args.known_hosts),
              "-o", "HostKeyAlgorithms=+ssh-rsa", "-i", str(args.key)]
    dest = "root@" + args.host

    def ssh(command):
        subprocess.run(["ssh", "-p", str(args.port), *common, dest, command], check=True)

    def upload(path, destpath):
        subprocess.run(["scp", "-P", str(args.port), *common, str(path),
                        dest + ":" + destpath], check=True)

    # Fail before uploading if a different device/toolchain is connected.
    ssh("test \"$(sysctl -n hw.machine)\" = iPad4,5 && "
        "test -x /usr/bin/clang-10 && "
        "test -d " + REMOTE + "/sdks/iPhoneOS12.4.sdk && "
        "test -x /usr/bin/ldid && echo CARDASH_DEVICE_CHECK_OK")
    if args.check:
        return
    ssh("mkdir -p " + REMOTE + "/car-dash")
    # Never overwrite this executable script with a partial transfer.
    upload(ROOT / "build_cardash.sh", REMOTE + "/build_cardash.sh.new")
    ssh("sh -n " + REMOTE + "/build_cardash.sh.new && mv -f " +
        REMOTE + "/build_cardash.sh.new " + REMOTE + "/build_cardash.sh")
    manifest = {}
    for name, target in FILES.items():
        data = (ROOT / name).read_bytes()
        manifest[target] = hashlib.sha256(data).hexdigest()
        upload(ROOT / name, REMOTE + "/car-dash/" + target + ".sync.new")
        ssh("mv -f " + shlex.quote(REMOTE + "/car-dash/" + target + ".sync.new") +
            " " + shlex.quote(REMOTE + "/car-dash/" + target))
    checks = "\n".join(digest + "  " + name for name, digest in manifest.items())
    ssh("cd " + REMOTE + "/car-dash && printf '%s\\n' " +
        shlex.quote(checks) + " | /usr/bin/sha256sum -c -")
    mode = "--install" if args.install else "--build-only"
    ssh("sh " + REMOTE + "/build_cardash.sh " + mode)
    # A local source manifest, not a claim of bit-identical executable builds.
    evidence = ROOT / "work/cardash-build"
    evidence.mkdir(parents=True, exist_ok=True)
    (evidence / "source-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    if args.launch:
        ssh("su - mobile -c '/usr/bin/uiopen cardash://home/force'")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(exc.returncode)
