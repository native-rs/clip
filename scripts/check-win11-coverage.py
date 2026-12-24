#!/usr/bin/env python3
"""Aggregate immutable same-attempt Clip ARM64 QA lane receipts.

A known Microsoft setup overlay is a host limitation, never product success.
No receipt can replace actual install/package evidence at either requested DPI.
"""
import argparse
import copy
import json
import ntpath
from pathlib import Path
import re
import sys
import tempfile
import unittest

LANES = {(100, 1), (150, 1), (150, 2), (150, 3)}
SCHEMA = "native.clip.win11-coverage.v1"
REPO_ID = 1491166842
ARP = "native.Clip.Preview_is1"
HEX40 = re.compile(r"[0-9a-f]{40}")
HEX64 = re.compile(r"[0-9a-f]{64}")
VERSION = re.compile(r"\d+\.\d+\.\d+")
NUMBER = re.compile(r"[1-9][0-9]*")


class EvidenceError(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise EvidenceError(reason)


def as_object(obj, name):
    require(type(obj) is dict, f"{name}: expected object")
    return obj


def exact_keys(obj, keys, name):
    as_object(obj, name)
    require(set(obj) == set(keys.split()), f"{name}: unexpected or absent fields")


def need_keys(obj, keys, name):
    as_object(obj, name)
    require(set(keys.split()) <= obj.keys(), f"{name}: absent fields")


def integer(value, name, minimum=1):
    require(type(value) is int and value >= minimum, f"{name}: invalid integer")


def decimal(value, name):
    require(type(value) is str and NUMBER.fullmatch(value), f"{name}: invalid decimal ID")


def hash_field(value, regex, name):
    require(type(value) is str and regex.fullmatch(value), f"{name}: invalid hash")


def exact(obj, expected, name):
    for key, value in expected.items():
        require(key in obj and type(obj[key]) is type(value) and obj[key] == value,
                f"{name}.{key}: expected {value!r}")


def load_json(path):
    def pairs(items):
        obj = {}
        for key, val in items:
            require(key not in obj, f"{path}: duplicate JSON key {key}")
            obj[key] = val
        return obj
    try:
        # Receipt files written with utf8NoBOM. Tolerate a UTF-8 BOM from PowerShell.
        return json.loads(path.read_text(encoding="utf-8-sig"), object_pairs_hook=pairs,
                          parse_constant=lambda value: (_ for _ in ()).throw(
                              EvidenceError(f"{path}: invalid JSON constant {value}")))
    except (OSError, UnicodeError, json.JSONDecodeError) as err:
        raise EvidenceError(f"{path}: {err}") from err


def validate_build(build, source):
    hash_field(source, HEX40, "source")
    exact_keys(build, "schema source setup_sdk app_id version bridge sdk payloads", "build")
    exact(build, {"schema": "native.binding.qa.v1", "source": source, "app_id": "native.clip"}, "build")
    require(type(build["version"]) is str and VERSION.fullmatch(build["version"]), "invalid build version")
    for field in ("setup_sdk", "bridge", "sdk"):
        hash_field(build[field], HEX40, f"build.{field}")
    exact_keys(build["payloads"], "inno native-preview", "build.payloads")
    for name, family in build["payloads"].items():
        exact_keys(family, "exe exe_sha256 setup_sha256", f"build.{name}")
        exact(family, {"exe": "Buffer.exe"}, f"build.{name}")
        hash_field(family["exe_sha256"], HEX64, f"build.{name}.exe_sha256")
        hash_field(family["setup_sha256"], HEX64, f"build.{name}.setup_sha256")
    return build["payloads"]["native-preview"]


def official_overlay(desktop):
    """Match the passive classifier's exact observed full-screen host identity."""
    need_keys(desktop, "systemHostSigner systemHostPath systemRoot systemHostClass", "desktop host")
    signer = desktop["systemHostSigner"]
    require(type(signer) is str and re.search(r"(^|, )O=Microsoft Corporation(,|$)", signer),
            "desktop host signer is not Microsoft Corporation")
    klass = desktop["systemHostClass"]
    require(type(klass) is str and klass == "Windows.UI.Core.CoreWindow", "desktop host class mismatch")
    root, path = desktop["systemRoot"], desktop["systemHostPath"]
    require(type(root) is str and type(path) is str and
            re.fullmatch(r"[A-Za-z]:[\\/][^\\/:]+", root),
            "desktop system root is not absolute")
    # Do not allow alternate path spellings, traversals, UNC or mere basenames.
    expected = ntpath.join(root, "System32", "WWAHost.exe")
    require(ntpath.normcase(path) == ntpath.normcase(expected), "desktop host image path mismatch")


def validate_desktop(desktop, scale):
    need_keys(desktop, "status beforeProductLaunch scale dpi os hostArch monitorWidth monitorHeight probeCount reason systemHostSigner",
              "desktop")
    exact(desktop, {"beforeProductLaunch": True, "scale": scale,
                    "hostArch": "Arm64", "probeCount": 9}, "desktop")
    for field in ("dpi", "monitorWidth", "monitorHeight"):
        integer(desktop[field], f"desktop.{field}")
    require(type(desktop["os"]) is str and re.search(r"\bWindows 11\b", desktop["os"], re.I),
            "desktop OS is not Windows 11")
    require(type(desktop["reason"]) is str, "desktop reason must be text")
    status = desktop["status"]
    require(type(status) is str, "desktop status must be text")
    wanted = scale * 96 // 100
    if status == "available":
        require(desktop["dpi"] == wanted, "available desktop has wrong physical DPI")
        require(desktop["reason"] == "" and desktop["systemHostSigner"] is None,
                "available desktop cannot also claim an overlay")
        require(desktop.get("settings") is None and desktop.get("oobeHeadline") is None,
                "available desktop cannot also claim blocked settings")
    elif status == "not-tested-host-overlay":
        require(desktop["dpi"] == wanted, "package-only desktop has wrong physical DPI")
        official_overlay(desktop)
        require(bool(desktop["reason"]), "overlay diagnosis missing")
        require(desktop.get("settings") is None and desktop.get("oobeHeadline") is None,
                "DPI-qualified overlay cannot also claim scale acquisition failure")
    elif status == "not-tested-settings-unavailable":
        require(desktop["dpi"] != wanted, "settings unavailable requires wrong measured DPI")
        official_overlay(desktop)
        require(bool(desktop["reason"]), "settings-blocker diagnosis missing")
        exact(desktop, {"oobeHeadline": "Choose privacy settings for your device"}, "desktop")
        settings = desktop.get("settings")
        exact_keys(settings, "status wantedDpi actualDpi attempts beforeProductLaunch", "settings")
        exact(settings, {"status": "settings-unavailable-before-install", "wantedDpi": wanted,
                         "actualDpi": desktop["dpi"], "attempts": 3,
                         "beforeProductLaunch": True}, "settings")
    else:
        raise EvidenceError(f"unknown desktop status {status!r}")
    return status


def validate_package(package, build, family, wanted):
    exact_keys(package, "version setup_name setup_sha256 setup_bytes exe_name exe_sha256 exe_bytes removed hostArch osBuild osProductType dpi_before dpi_after",
               "package")
    exact(package, {"version": build["version"],
                    "setup_name": f"Clip-Preview-Setup-{build['version']}-x64.exe",
                    "setup_sha256": family["setup_sha256"], "exe_name": family["exe"],
                    "exe_sha256": family["exe_sha256"], "removed": True, "hostArch": "Arm64",
                    "osProductType": 1, "dpi_before": wanted, "dpi_after": wanted}, "package")
    integer(package["setup_bytes"], "package.setup_bytes")
    integer(package["exe_bytes"], "package.exe_bytes")
    integer(package["osBuild"], "package.osBuild", 22000)


def validate_interaction(binding, geometry, build, package, source, run_id, wanted):
    exact_keys(binding, "schema repository_id component tag source_commit sdk_rev bridge_rev scenario platform hostArch hostOS packages", "binding")
    exact(binding, {"schema": "native.binding-evidence.v1", "repository_id": REPO_ID,
                    "component": "native.clip", "tag": "v" + build["version"], "source_commit": source,
                    "sdk_rev": build["sdk"], "bridge_rev": build["bridge"], "scenario": "clean",
                    "platform": "windows-x64", "hostArch": "Arm64"}, "binding")
    require(type(binding["hostOS"]) is str and re.search(r"\bWindows 11\b", binding["hostOS"], re.I),
            "binding host OS is not Windows 11")
    rows = binding["packages"]
    require(type(rows) is list and len(rows) == 1, "one native-setup binding package expected")
    row = rows[0]
    exact_keys(row, "family asset_name asset_bytes asset_sha256 installed_exe installed_exe_bytes installed_exe_sha256 arp_identity windows_run_id", "binding package")
    exact(row, {"family": "native-setup", "asset_name": package["setup_name"],
                "asset_bytes": package["setup_bytes"], "asset_sha256": package["setup_sha256"],
                "installed_exe": package["exe_name"], "installed_exe_bytes": package["exe_bytes"],
                "installed_exe_sha256": package["exe_sha256"], "arp_identity": ARP,
                "windows_run_id": int(run_id)}, "binding package")
    exact_keys(geometry, "light dark", "geometry")
    for theme, angles in geometry.items():
        need_keys(angles, "before after reopened", f"geometry.{theme}")
        for phase in ("before", "after", "reopened"):
            obj = as_object(angles[phase], f"geometry.{theme}.{phase}")
            exact(obj, {"dpi": wanted}, f"geometry.{theme}.{phase}")


def validate_lane(report, build, family, source, run_id, attempt, expected_lane):
    exact_keys(report, "schema source run_id attempt scale replica desktop package binding geometry", "lane")
    scale, replica = expected_lane
    exact(report, {"schema": SCHEMA, "source": source, "run_id": run_id, "attempt": attempt,
                   "scale": scale, "replica": replica}, "lane")
    status = validate_desktop(report["desktop"], scale)
    if status == "not-tested-settings-unavailable":
        require(report["package"] is None and report["binding"] is None and report["geometry"] is None,
                "ineligible host must not contain product receipts")
        return status
    wanted = scale * 96 // 100
    validate_package(report["package"], build, family, wanted)
    if status == "not-tested-host-overlay":
        require(report["binding"] is None and report["geometry"] is None,
                "occluded desktop cannot contain interaction evidence")
    else:
        validate_interaction(report["binding"], report["geometry"], build, report["package"], source, run_id, wanted)
    return status


def aggregate(root, build, source, run_id, attempt):
    decimal(run_id, "run_id")
    decimal(attempt, "attempt")
    family = validate_build(build, source)
    require(root.is_dir(), "receipt root missing")
    expected = {f"win11-coverage-{scale}-{replica}-attempt-{attempt}": (scale, replica)
                for scale, replica in LANES}
    entries = list(root.iterdir())
    require(len(entries) == len(expected) and {entry.name for entry in entries} == set(expected),
            "missing, duplicate, unexpected, or stale attempt artifact directory")
    result = {}
    packages = set()
    for entry in sorted(entries):
        require(entry.is_dir() and not entry.is_symlink(), f"{entry}: not an artifact directory")
        paths = list(entry.iterdir())
        require(len(paths) == 1 and paths[0].name == "coverage.json" and paths[0].is_file() and
                not paths[0].is_symlink(), f"{entry}: expected exactly one coverage.json")
        lane = expected[entry.name]
        report = load_json(paths[0])
        try:
            status = validate_lane(report, build, family, source, run_id, attempt, lane)
        except EvidenceError as err:
            raise EvidenceError(f"{entry.name}: {err}") from err
        result[lane] = status
        if status != "not-tested-settings-unavailable":
            packages.add(lane[0])
    require(packages == {100, 150}, "missing actual verified package/install at 96 or 144 DPI")
    return result


def summarize(result):
    lines = []
    real_interactions = 0
    for (scale, replica), status in sorted(result.items()):
        prefix = f"{scale}% ({scale * 96 // 100} DPI), replica {replica}: "
        if status == "available":
            real_interactions += 1
            lines.append(prefix + "PASS real package/install/uninstall, light/dark panel and physical Win+V.")
        elif status == "not-tested-host-overlay":
            lines.append(prefix + "PASS real package/install/uninstall only; panel and Win+V NOT TESTED (Microsoft WWAHost overlay).")
        else:
            lines.append(prefix + "NOT TESTED: neither package nor interaction, actual scale unavailable under Windows setup overlay.")
    lines.append("Required package/install coverage: verified actual 96 and 144 DPI.")
    if not real_interactions:
        lines.append("Real interactive Windows 11 ARM64 panel and Win+V: UNKNOWN; no eligible interactive desktop.")
    else:
        lines.append(f"Real interactive Windows 11 ARM64: {real_interactions} lane(s) passed; no inference for unavailable lanes.")
    lines.append("Windows 11 x64 native host: UNKNOWN; ARM64 emulates x64 application.")
    return "\n".join(lines)


class CoverageTests(unittest.TestCase):
    source = "a" * 40
    run_id = "1234567"
    attempt = "2"
    version = "0.9.12"

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        family = {"exe": "Buffer.exe", "exe_sha256": "b" * 64, "setup_sha256": "c" * 64}
        self.build = dict(schema="native.binding.qa.v1", source=self.source, setup_sdk="d" * 40,
                          app_id="native.clip", version=self.version, bridge="e" * 40, sdk="f" * 40,
                          payloads={"inno": dict(family), "native-preview": dict(family)})
        for lane in LANES:
            self.write(lane, self.sample(lane, "available" if lane == (100, 1) else
                                         "not-tested-host-overlay" if lane == (150, 1) else
                                         "not-tested-settings-unavailable"))

    def sample(self, lane, status):
        scale, replica = lane
        wanted = scale * 96 // 100
        desktop = dict(status=status, beforeProductLaunch=True, scale=scale,
                       dpi=wanted, os="Microsoft Windows 11 Pro", hostArch="Arm64",
                       monitorWidth=1920, monitorHeight=1080, probeCount=9,
                       reason="", systemHostSigner=None)
        package = dict(version=self.version, setup_name=f"Clip-Preview-Setup-{self.version}-x64.exe",
                       setup_sha256="c" * 64, setup_bytes=50, exe_name="Buffer.exe",
                       exe_sha256="b" * 64, exe_bytes=100, removed=True, hostArch="Arm64",
                       osBuild=26200, osProductType=1, dpi_before=wanted, dpi_after=wanted)
        binding = geometry = None
        if status == "available":
            binding = dict(schema="native.binding-evidence.v1", repository_id=REPO_ID,
                           component="native.clip", tag="v" + self.version, source_commit=self.source,
                           sdk_rev=self.build["sdk"], bridge_rev=self.build["bridge"], scenario="clean",
                           platform="windows-x64", hostArch="Arm64", hostOS=desktop["os"],
                           packages=[dict(family="native-setup", asset_name=package["setup_name"],
                                          asset_bytes=package["setup_bytes"], asset_sha256=package["setup_sha256"],
                                          installed_exe=package["exe_name"], installed_exe_bytes=package["exe_bytes"],
                                          installed_exe_sha256=package["exe_sha256"], arp_identity=ARP,
                                          windows_run_id=int(self.run_id))])
            geometry = {theme: {phase: {"dpi": wanted} for phase in ("before", "after", "reopened")}
                        for theme in ("light", "dark")}
        else:
            desktop.update(reason="Full-screen Microsoft host", systemHostSigner="CN=Microsoft Windows, O=Microsoft Corporation, C=US",
                           systemRoot=r"C:\Windows", systemHostPath=r"C:\Windows\System32\WWAHost.exe",
                           systemHostClass="Windows.UI.Core.CoreWindow")
            if status == "not-tested-settings-unavailable":
                desktop.update(dpi=96 if wanted != 96 else 144,
                               oobeHeadline="Choose privacy settings for your device")
                desktop["settings"] = dict(status="settings-unavailable-before-install", wantedDpi=wanted,
                                           actualDpi=desktop["dpi"], attempts=3, beforeProductLaunch=True)
                package = None
        return dict(schema=SCHEMA, source=self.source, run_id=self.run_id, attempt=self.attempt,
                    scale=scale, replica=replica, desktop=desktop, package=package,
                    binding=binding, geometry=geometry)

    def path(self, lane):
        return self.root / f"win11-coverage-{lane[0]}-{lane[1]}-attempt-{self.attempt}" / "coverage.json"

    def write(self, lane, report):
        path = self.path(lane)
        path.parent.mkdir(exist_ok=True)
        path.write_text(json.dumps(report), encoding="utf-8")

    def edit(self, lane, change):
        report = load_json(self.path(lane))
        change(report)
        self.write(lane, report)

    def check(self):
        return aggregate(self.root, self.build, self.source, self.run_id, self.attempt)

    def fails(self, message):
        with self.assertRaisesRegex(EvidenceError, message):
            self.check()

    def test_mix(self):
        result = self.check()
        self.assertIn("1 lane(s) passed", summarize(result))
        self.assertIn("neither package nor interaction", summarize(result))

    def test_no_interactions_is_unknown(self):
        self.write((100, 1), self.sample((100, 1), "not-tested-host-overlay"))
        self.assertIn("UNKNOWN; no eligible interactive desktop", summarize(self.check()))

    def test_wrong_dpi(self):
        self.edit((150, 1), lambda r: r["package"].update(dpi_after=96))
        self.fails("dpi_after")

    def test_no_actual_144(self):
        self.write((150, 1), self.sample((150, 1), "not-tested-settings-unavailable"))
        self.fails("missing actual verified package")

    def test_missing_lane(self):
        path = self.path((150, 3))
        path.unlink()
        path.parent.rmdir()
        self.fails("artifact directory")

    def test_duplicate_lane(self):
        self.edit((150, 3), lambda r: r.update(replica=2))
        self.fails("replica")

    def test_missing_binding(self):
        self.edit((100, 1), lambda r: r.update(binding=None))
        self.fails("binding")

    def test_wrong_geometry_frame(self):
        self.edit((100, 1), lambda r: r["geometry"]["dark"]["reopened"].update(dpi=144))
        self.fails("geometry.dark.reopened.dpi")

    def test_false_host_signature(self):
        self.edit((150, 2), lambda r: r["desktop"].update(systemHostSigner="CN=Untrusted"))
        self.fails("host signer")

    def test_wrong_host_path(self):
        self.edit((150, 2), lambda r: r["desktop"].update(systemHostPath=r"C:\Other\WWAHost.exe"))
        self.fails("host image path")

    def test_not_oobe(self):
        self.edit((150, 2), lambda r: r["desktop"].update(oobeHeadline="Another window"))
        self.fails("oobeHeadline")

    def test_stale_attempt(self):
        self.edit((150, 3), lambda r: r.update(attempt="1"))
        self.fails("attempt")

    def test_wrong_package_hash(self):
        self.edit((150, 1), lambda r: r["package"].update(exe_sha256="d" * 64))
        self.fails("exe_sha256")

    def test_wrong_binding_hash(self):
        self.edit((100, 1), lambda r: r["binding"]["packages"][0].update(asset_sha256="d" * 64))
        self.fails("asset_sha256")

    def test_no_false_success_receipt(self):
        self.edit((150, 3), lambda r: r.update(package=self.sample((100, 1), "available")["package"]))
        self.fails("must not contain product receipts")

    def test_bool_is_not_int(self):
        self.edit((150, 1), lambda r: r["package"].update(osProductType=True))
        self.fails("osProductType")

    def test_unknown_status(self):
        self.edit((150, 1), lambda r: r["desktop"].update(status="generic-error"))
        self.fails("unknown desktop status")

    def test_duplicate_json_key(self):
        p = self.path((150, 3))
        p.write_text(p.read_text()[:-1] + ", \"replica\": 3}", encoding="utf-8")
        self.fails("duplicate JSON key")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path)
    parser.add_argument("--build", type=Path)
    parser.add_argument("--source")
    parser.add_argument("--run-id")
    parser.add_argument("--attempt")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(CoverageTests)
        return 0 if unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful() else 1
    if any(v is None for v in (args.root, args.build, args.source, args.run_id, args.attempt)):
        parser.error("--root --build --source --run-id --attempt are required")
    try:
        result = aggregate(args.root, load_json(args.build), args.source, args.run_id, args.attempt)
    except EvidenceError as err:
        print(f"Coverage gate failed: {err}", file=sys.stderr)
        return 1
    print(summarize(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
