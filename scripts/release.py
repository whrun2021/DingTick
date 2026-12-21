#!/usr/bin/env python3

import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from urllib.parse import quote
import zipfile


ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "apps/macos/DingTick.xcodeproj"
DWS_REPO = "DingTalk-Real-AI/dingtalk-workspace-cli"
ARCHITECTURES = {"arm64": "arm64", "x86_64": "amd64"}
EDITIONS = ("without-dws", "with-dws")


def command(*args, **kwargs):
    return subprocess.run(args, cwd=ROOT, check=True, text=True, **kwargs)


def output(*args):
    return command(*args, stdout=subprocess.PIPE).stdout.strip()


def api(endpoint):
    return json.loads(output("gh", "api", endpoint))


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def check_checkout(head):
    if output("git", "rev-parse", "HEAD") != head or output(
        "git", "status", "--porcelain", "--", "apps", "spec", ".github/workflows",
    ):
        raise RuntimeError("Use the committed app, test fixture, and workflow sources for the release")


def current_release(repo, tag):
    result = subprocess.run(
        ["gh", "release", "view", tag, "--repo", repo, "--json", "databaseId"],
        cwd=ROOT, capture_output=True, text=True,
    )
    if result.returncode == 0:
        return api(f"repos/{repo}/releases/{json.loads(result.stdout)['databaseId']}")
    if result.stderr.strip().lower() != "release not found":
        raise RuntimeError(result.stderr.strip() or "Could not look up the GitHub release")
    return None


def check_tag(repo, tag, head):
    ref = f"refs/tags/{tag}"
    matches = api(f"repos/{repo}/git/matching-refs/tags/{tag}")
    for match in matches:
        if match["ref"] != ref:
            continue
        target = match["object"]
        while target["type"] == "tag":
            target = api(f"repos/{repo}/git/tags/{target['sha']}")["object"]
        if target["sha"] != head:
            raise RuntimeError(f"GitHub tag {tag} already points to a different commit")


def resolve_inputs(args):
    if sys.platform != "darwin":
        raise RuntimeError("Run the release script on a Mac with Xcode installed")
    head = output("git", "rev-parse", "HEAD")
    check_checkout(head)
    repo = output("gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner")
    ref = args.ref or api(f"repos/{repo}")["default_branch"]
    if api(f"repos/{repo}/commits/{quote(ref, safe='')}")["sha"] != head:
        raise RuntimeError(f"Local HEAD differs from GitHub ref {ref}. Sync the release commit first")

    with (ROOT / "apps/macos/Scripts/Info.plist").open("rb") as info:
        mac_version = plistlib.load(info)["CFBundleShortVersionString"]
    settings = json.loads(output(
        "xcodebuild", "-project", PROJECT, "-scheme", "DingTick", "-configuration", "Release",
        "-destination", "generic/platform=macOS", "-showBuildSettings", "-json",
    ))
    app = next(target["buildSettings"] for target in settings if target["target"] == "DingTick")
    versions = {
        "macOS Info.plist": mac_version,
        "macOS Xcode project": app["MARKETING_VERSION"],
        "Windows Tauri": json.loads((ROOT / "apps/windows/src-tauri/tauri.conf.json").read_text())["version"],
    }
    for component, version in versions.items():
        if version != args.tag[1:]:
            raise RuntimeError(f"{component} version is {version}, expected {args.tag[1:]}")
    team = app.get("DEVELOPMENT_TEAM")
    if not team:
        raise RuntimeError("Set the DingTick signing team in Xcode")
    return repo, head, ref, team


def launch_windows(repo, ref, tag, dws_tag):
    response = output(
        "gh", "workflow", "run", "release.yml", "--repo", repo, "--ref", ref,
        "-f", f"tag={tag}", "-f", f"dws_tag={dws_tag}",
    )
    match = re.search(r"/actions/runs/(\d+)", response)
    if not match:
        raise RuntimeError("GitHub CLI did not return a workflow run URL. Upgrade gh before retrying")
    print(f"Windows CI: {response}", flush=True)
    return match[1]


def prepare_dws(work, arch, release):
    name = f"dws-darwin-{ARCHITECTURES[arch]}.tar.gz"
    asset = next((asset for asset in release["assets"] if asset["name"] == name), None)
    if not asset or not asset.get("digest"):
        raise RuntimeError(f"DWS {release['tag_name']} has no verifiable {name} asset")
    with tempfile.TemporaryDirectory(dir=work) as temporary:
        command(
            "gh", "release", "download", release["tag_name"], "--repo", DWS_REPO,
            "--pattern", name, "--dir", temporary,
        )
        archive = Path(temporary) / name
        if f"sha256:{sha256(archive)}" != asset["digest"]:
            raise RuntimeError(f"GitHub's SHA256 differs for {name}")
        stage = work / f"dws-{arch}"
        stage.mkdir(exist_ok=True)
        with tarfile.open(archive) as source:
            for filename in ("dws", "LICENSE", "NOTICE"):
                matches = [
                    member for member in source.getmembers()
                    if member.isfile() and PurePosixPath(member.name).name == filename
                ]
                if len(matches) != 1:
                    raise RuntimeError(f"Expected one {filename} in {name}")
                with source.extractfile(matches[0]) as stream, (stage / filename).open("wb") as destination:
                    shutil.copyfileobj(stream, destination)
        (stage / "dws").chmod(0o755)
        if output("lipo", "-archs", stage / "dws") != arch:
            raise RuntimeError(f"Unexpected DWS architecture for {name}")
    return stage


def submit_macos(work, variant, arch, stage, export_options):
    archive = work / f"{variant}.xcarchive"
    submitted = work / f"{variant}.submitted"
    if not archive.exists():
        env = os.environ.copy()
        env.pop("DINGTICK_DWS_RELEASE_DIR", None)
        if stage:
            env["DINGTICK_DWS_RELEASE_DIR"] = str(stage)
        print(f"Archiving macOS {variant}", flush=True)
        with tempfile.TemporaryDirectory(dir=work) as temporary:
            staged_archive = Path(temporary) / archive.name
            command(
                "xcodebuild", "-quiet", "archive", "-project", PROJECT, "-scheme", "DingTick",
                "-configuration", "Release", "-destination", "generic/platform=macOS",
                "-derivedDataPath", work / f"xcode-{arch}", "-archivePath", staged_archive,
                "-allowProvisioningUpdates", f"ARCHS={arch}", "ONLY_ACTIVE_ARCH=NO", env=env,
            )
            app = staged_archive / "Products/Applications/DingTick.app"
            if (app / "Contents/Helpers/dws").is_file() != bool(stage):
                raise RuntimeError(f"Unexpected DWS contents in {variant} archive")
            staged_archive.rename(archive)
    if not submitted.exists():
        log_path = work / f"{variant}-notary-upload.log"
        print(f"Submitting macOS {variant} to Apple. Log: {log_path}", flush=True)
        with log_path.open("w") as log:
            try:
                command(
                    "xcodebuild", "-exportArchive", "-archivePath", archive,
                    "-exportOptionsPlist", export_options, "-allowProvisioningUpdates",
                    stdout=log, stderr=subprocess.STDOUT,
                )
            except subprocess.CalledProcessError:
                raise RuntimeError(f"Apple notarization upload failed. See {log_path}") from None
        submitted.touch()
    return archive


def notarized_app(work, archive):
    exported = work / f"{archive.stem}-notarized"
    deadline = time.monotonic() + 45 * 60
    while not exported.exists():
        with tempfile.TemporaryDirectory(dir=work) as temporary:
            staging = Path(temporary) / "export"
            result = subprocess.run(
                ["xcodebuild", "-exportNotarizedApp", "-archivePath", archive, "-exportPath", staging],
                cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            )
            (work / f"{archive.stem}-notary-export.log").write_text(result.stdout)
            if result.returncode == 0:
                if not (staging / "DingTick.app").is_dir():
                    raise RuntimeError(f"Xcode did not export DingTick.app for {archive.stem}")
                staging.rename(exported)
                break
            if time.monotonic() >= deadline or not re.search(
                r"not yet|in progress|processing|pending|not been notarized|"
                r"unable to find a notarized archive|no notarization record",
                result.stdout, re.IGNORECASE,
            ):
                raise RuntimeError(f"Notarization export failed for {archive.stem}\n{result.stdout}")
            print(f"Waiting for Apple notarization for {archive.stem}", flush=True)
            time.sleep(30)
    return exported / "DingTick.app"


def verify_app(app, arch, edition):
    if output("lipo", "-archs", app / "Contents/MacOS/DingTick") != arch:
        raise RuntimeError(f"Unexpected app architecture in {app}")
    helper = app / "Contents/Helpers/dws"
    if edition == "with-dws":
        if output("lipo", "-archs", helper) != arch:
            raise RuntimeError(f"Unexpected DWS architecture in {app}")
        for filename in ("LICENSE", "NOTICE"):
            if not (app / "Contents/Resources/DingTalk" / filename).stat().st_size:
                raise RuntimeError(f"Missing DWS {filename} in {app}")
    elif helper.exists():
        raise RuntimeError(f"Found DWS in the {edition} build")
    command("codesign", "--verify", "--deep", "--strict", app)
    command("xcrun", "stapler", "validate", app)
    command("spctl", "--assess", "--type", "execute", "--verbose=2", app)


def macos_images(work, assets, tag, team, release):
    options = work / "notarization.plist"
    options.write_bytes(plistlib.dumps({
        "method": "developer-id", "destination": "upload", "signingStyle": "automatic", "teamID": team,
    }))
    images = {}
    for arch in ARCHITECTURES:
        for edition in EDITIONS:
            variant = f"{arch}-{edition}"
            image = assets / f"DingTick-{tag}-macos-{variant}.dmg"
            archive = None
            if not image.exists():
                dws = None
                if edition == "with-dws" and not (work / f"{variant}.xcarchive").exists():
                    dws = prepare_dws(work, arch, release)
                archive = submit_macos(work, variant, arch, dws, options)
            images[image] = (arch, edition, archive)

    for image, (arch, edition, archive) in images.items():
        with tempfile.TemporaryDirectory(dir=work) as temporary:
            stage = Path(temporary)
            candidate = image
            if archive:
                source = stage / "source"
                source.mkdir()
                command("ditto", notarized_app(work, archive), source / "DingTick.app")
                (source / "Applications").symlink_to("/Applications")
                candidate = stage / image.name
                command(
                    "hdiutil", "create", "-quiet", "-volname", "叮刻", "-fs", "HFS+",
                    "-srcfolder", source, "-format", "UDZO", candidate,
                )
            command("hdiutil", "verify", "-quiet", candidate)
            mount = stage / "mounted"
            mount.mkdir()
            command("hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", mount, candidate)
            try:
                verify_app(mount / "DingTick.app", arch, edition)
            finally:
                command("hdiutil", "detach", "-quiet", mount)
            if archive:
                candidate.rename(image)
    return list(images)


def windows_installers(work, assets, repo, tag, run_id, head):
    endpoint = f"repos/{repo}/actions/runs/{run_id}"
    if api(endpoint)["head_sha"] != head:
        raise RuntimeError("Windows CI ran against a different commit")
    command("gh", "run", "watch", run_id, "--repo", repo, "--exit-status")
    artifacts = api(f"{endpoint}/artifacts")["artifacts"]
    installers = []
    manifests = []
    for edition in EDITIONS:
        name = f"DingTick-{tag}-windows-x64-{edition}-setup.exe"
        installer = assets / name
        installers.append(installer)
        matches = [
            artifact for artifact in artifacts
            if artifact["name"] == f"release-windows-x64-{edition}" and not artifact["expired"]
        ]
        if len(matches) != 1 or not matches[0].get("digest"):
            raise RuntimeError(f"Expected a verifiable {edition} installer from Windows CI")
        artifact = matches[0]
        archive = work / f"windows-{edition}-{artifact['id']}.zip"
        if not archive.exists() or f"sha256:{sha256(archive)}" != artifact["digest"]:
            with archive.open("wb") as stream:
                command("gh", "api", f"repos/{repo}/actions/artifacts/{artifact['id']}/zip", stdout=stream)
        if f"sha256:{sha256(archive)}" != artifact["digest"]:
            raise RuntimeError(f"GitHub's SHA256 differs for {artifact['name']}")
        with zipfile.ZipFile(archive) as package:
            signature = name + ".sig"
            if sorted(package.namelist()) not in ([name], [name, signature]):
                raise RuntimeError(f"Unexpected files in {artifact['name']}")
            staged = installer.with_suffix(".part")
            with package.open(name) as source, staged.open("wb") as destination:
                shutil.copyfileobj(source, destination)
            staged.replace(installer)
            if signature in package.namelist():
                manifest = assets / f"windows-x64-{edition}.json"
                metadata = {
                    "version": tag[1:],
                    "url": f"https://github.com/{repo}/releases/download/{tag}/{name}",
                    "signature": package.read(signature).decode("ascii").strip(),
                }
                if not metadata["signature"]:
                    raise RuntimeError(f"Empty updater signature for {name}")
                manifest.write_text(json.dumps(metadata, indent=2) + "\n")
                manifests.append(manifest)
    if manifests and len(manifests) != len(EDITIONS):
        raise RuntimeError("Windows updater signatures must cover both editions")
    return installers + manifests


def publish(repo, tag, head, dws_tag, files, draft):
    release = current_release(repo, tag)
    if not release:
        notes = (
            "macOS 14.0 及以上支持 Apple 芯片（arm64）和 Intel 芯片（x86_64）。"
            "打开 DMG 后，将已签名并公证的叮刻拖入「应用程序」。\n\n"
            "Windows 10 / 11 使用 x64 安装程序。\n\n"
            f"文件名含 `with-dws` 的安装包内置钉钉 CLI DWS {dws_tag}。"
            "选择 `without-dws` 的用户可使用已安装的 DWS。"
        )
        command(
            "gh", "release", "create", tag, "--repo", repo, "--draft", "--target", head,
            "--title", f"叮刻 DingTick {tag}", "--notes", notes,
        )
        release = current_release(repo, tag)
    if not release["draft"] or release["target_commitish"] != head:
        raise RuntimeError(f"Release {tag} is already published or targets another commit")

    expected = {path.name: f"sha256:{sha256(path)}" for path in files}
    existing = {asset["name"]: asset for asset in release["assets"]}
    for name, asset in existing.items():
        if asset["state"] == "starter" and name in expected:
            # GitHub can leave an empty placeholder after an interrupted upload.
            command("gh", "release", "delete-asset", tag, name, "--repo", repo, "--yes")
            continue
        if name not in expected or asset["state"] != "uploaded" or expected[name] != asset.get("digest"):
            raise RuntimeError(f"An existing asset differs from the local release: {name}")
    for path in files:
        if path.name not in existing or existing[path.name]["state"] == "starter":
            command("gh", "release", "upload", tag, path, "--repo", repo)

    release = current_release(repo, tag)
    remote = {asset["name"]: asset["digest"] for asset in release["assets"] if asset["state"] == "uploaded"}
    if remote != expected or len(release["assets"]) != len(expected):
        raise RuntimeError("GitHub release assets differ from the files that were verified locally")
    if not draft:
        check_tag(repo, tag, head)
        command("gh", "release", "edit", tag, "--repo", repo, "--draft=false")
        release = current_release(repo, tag)
        if release["draft"]:
            raise RuntimeError(f"GitHub still reports {tag} as a draft")
        check_tag(repo, tag, head)
    print(release["html_url"], flush=True)


def run_release(args, repo, head, ref, team, work):
    state_file = work / "release.json"
    state = json.loads(state_file.read_text()) if state_file.exists() else {}
    dws_tag = args.dws_tag or state.get("dws_tag")
    dws_path = f"tags/{quote(dws_tag, safe='')}" if dws_tag else "latest"
    dws_release = api(f"repos/{DWS_REPO}/releases/{dws_path}")
    dws_tag = dws_release["tag_name"]
    inputs = {"repo": repo, "head": head, "team": team, "dws_tag": dws_tag}
    if state and any(state.get(key) != value for key, value in inputs.items()):
        raise RuntimeError(f"Release inputs changed since the previous attempt. Inspect {state_file}")

    release = current_release(repo, args.tag)
    if release and (not release["draft"] or release["target_commitish"] != head):
        raise RuntimeError(f"Release {args.tag} is already published or targets another commit")
    check_tag(repo, args.tag, head)
    print(f"Bundling DWS {dws_tag}", flush=True)
    run_id = state.get("windows_run")
    if not run_id:
        run_id = launch_windows(repo, ref, args.tag, dws_tag)
        temporary = state_file.with_suffix(".tmp")
        temporary.write_text(json.dumps(dict(inputs, windows_run=run_id), indent=2) + "\n")
        temporary.replace(state_file)

    assets = work / "assets"
    assets.mkdir(exist_ok=True)
    command(
        "xcrun", "swift", "test", "--package-path", ROOT / "apps/macos",
        "--scratch-path", work / "swift-tests", "--manifest-cache", "none",
        env=dict(os.environ, CLANG_MODULE_CACHE_PATH=str(work / "swift-tests/clang")),
    )
    macos = macos_images(work, assets, args.tag, team, dws_release)
    windows = windows_installers(work, assets, repo, args.tag, run_id, head)
    check_checkout(head)
    files = sorted(macos + windows)
    checksums = assets / "SHA256SUMS.txt"
    checksums.write_text("".join(f"{sha256(path)}  {path.name}\n" for path in files))
    publish(repo, args.tag, head, dws_tag, files + [checksums], args.draft)


def main():
    parser = argparse.ArgumentParser(description="Build and publish DingTick for macOS and Windows.")
    parser.add_argument("tag", help="DingTick version tag, for example v0.7.1")
    parser.add_argument("--ref", help="GitHub branch or tag for the current commit (default: default branch)")
    parser.add_argument("--dws-tag", help="Bundled DWS version (default: latest when starting the release)")
    parser.add_argument("--draft", action="store_true", help="Upload and verify assets without publishing")
    parser.add_argument("--check", action="store_true", help="Check the release commit, version, and Xcode team only")
    args = parser.parse_args()
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", args.tag):
        parser.error("tag must match the app version, for example v0.7.1")
    repo, head, ref, team = resolve_inputs(args)
    print(f"{repo} {args.tag} at {head} on {ref}, Xcode team {team}", flush=True)
    if args.check:
        return
    work = ROOT / "dist/release" / args.tag / "automation"
    work.mkdir(parents=True, exist_ok=True)
    with (work / "release.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError(f"Another release process is using {work}") from None
        run_release(args, repo, head, ref, team, work)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"Release failed: {error}", file=sys.stderr)
        sys.exit(1)
