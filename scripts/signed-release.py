"""Publish only the exact separately attested stable Clip draft.

No signing or OIDC authority in this script. The GitHub API exposes no CAS for
release promotion: an independently authorized repository writer could still
race between a check and a write. Rechecking before and after each mutation
limits unintended actions to the exact numeric draft, not a replacement tag.
This workflow is not a defense against compromised authorized producers or
deliberate edits by administrators. Only main-push release jobs call
its write modes, and those jobs have no signing privilege. Validation helpers
are tested on pull requests without network credentials.
"""
import hashlib
import io
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time
import tomllib
import zipfile

REPO = "native-rs/clip"
BASE = "repos/" + REPO
RID = 1491166842
OID = 367345899
MANIFEST = "native.binding-release.v1.json"
BUNDLE = "native.binding-release.v1.sigstore.json"
RECEIPT = "clip-release-draft.json"
STAGE = "native.binding-stage.v1.json"
MAX_INSTALLER = 96 * 1024 * 1024
ISSUER = "https://token.actions.githubusercontent.com"
SIGNER = "https://github.com/native-rs/sdk/.github/workflows/release-binding-attest.yml"
WORKFLOW = f"https://github.com/{REPO}/.github/workflows/windows.yml@refs/heads/main"


def require(ok, why):
    if not ok:
        raise ValueError(why)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def hex64(s):
    return type(s) is str and re.fullmatch(r"[a-f0-9]{64}", s) is not None


def hex40(s):
    return type(s) is str and re.fullmatch(r"[a-f0-9]{40}", s) is not None


def positive(n):
    return type(n) is int and 0 < n < 2**64


def pairs(items):
    result = {}
    for key, value in items:
        require(key not in result, "duplicate JSON key")
        result[key] = value
    return result


def decode(raw):
    return json.loads(raw, object_pairs_hook=pairs, parse_constant=lambda _: (_ for _ in ()).throw(ValueError("nonfinite JSON")))


def run(*args, timeout=120):
    return subprocess.run(args, stdout=subprocess.PIPE, check=True, timeout=timeout).stdout


def api(path, *args):
    return decode(run("gh", "api", path, *args))


def actions_zip(aid):
    # Actions ZIP endpoint negotiates JSON, redirects to the immutable binary
    # archive, and returns raw bytes. Release assets use a different MIME type.
    # Do not request application/octet-stream from the Actions API (HTTP 415).
    require(positive(aid), "invalid artifact ZIP ID")
    return run("gh", "api", "-H", "Accept: application/vnd.github+json",
        f"{BASE}/actions/artifacts/{aid}/zip")


def page(path):
    pages = decode(run("gh", "api", "--paginate", "--slurp", path + "?per_page=100"))
    require(type(pages) is list and len(pages) <= 10, "release pagination limit")
    return [entry for p in pages for entry in p]


def identity():
    e = os.environ
    require(e.get("GITHUB_REPOSITORY") == REPO and e.get("GITHUB_REPOSITORY_ID") == str(RID)
            and e.get("GITHUB_REPOSITORY_OWNER_ID") == str(OID)
            and e.get("GITHUB_EVENT_NAME") == "push" and e.get("GITHUB_REF") == "refs/heads/main"
            and e.get("GITHUB_WORKFLOW_REF") == WORKFLOW.removeprefix("https://github.com/")
            and e.get("RUNNER_ENVIRONMENT") == "github-hosted" and hex40(e.get("GITHUB_SHA")), "not a permitted Clip main release job")
    run_id, attempt = int(e["GITHUB_RUN_ID"]), int(e["GITHUB_RUN_ATTEMPT"])
    require(positive(run_id) and positive(attempt), "invalid run identity")
    return e["GITHUB_SHA"], run_id, attempt


def version():
    value = tomllib.loads(Path("Cargo.toml").read_text())["package"]["version"]
    require(re.fullmatch(r"(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})", value), "invalid release version")
    return value


def semver(tag):
    require(type(tag) is str and re.fullmatch(r"v(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})", tag), "expected stable tag")
    return tuple(map(int, tag[1:].split(".")))


def installers(ver):
    return f"Clip-Preview-Setup-{ver}-x64.exe", f"Clip-Setup-{ver}.exe"


def expected_names(ver):
    return sorted(n for f in installers(ver) for n in (f, f + ".sha256"))


def exact_release(tag):
    rows = [r for r in page(BASE + "/releases") if r.get("tag_name") == tag]
    require(len(rows) <= 1, "ambiguous release tag")
    return rows[0] if rows else None


def asset_map(release, names):
    rows = release["assets"]
    require(type(rows) is list and sorted(x["name"] for x in rows) == sorted(names), "unexpected or missing release assets")
    assets = {}
    ids = set()
    for x in rows:
        digest = x.get("digest")
        require(x["name"] not in assets and positive(x["id"]) and x["id"] not in ids
                and x["state"] == "uploaded" and positive(x["size"])
                and x["size"] <= MAX_INSTALLER and type(digest) is str and digest.startswith("sha256:")
                and hex64(digest[7:]), "invalid uploaded asset")
        ids.add(x["id"])
        assets[x["name"]] = dict(id=x["id"], size=x["size"], sha256=digest[7:])
    return assets


def draft_state(release, tag, commit, names, expected_id=None):
    require(release is not None and release["draft"] is True and release["prerelease"] is False
            and release["tag_name"] == tag and release["target_commitish"] == commit
            and positive(release["id"]) and (expected_id is None or release["id"] == expected_id),
            "draft no longer has the reviewed identity")
    return asset_map(release, names)


def exact_tag(tag, commit):
    semver(tag)
    ref = api(BASE + "/git/ref/tags/" + tag)
    # This pipeline creates only lightweight tags. A branch of identical name,
    # an annotated/unpeeled tag, or a moved/deleted tag is never accepted.
    require(ref["ref"]=="refs/tags/"+tag and ref["object"]["type"]=="commit"
        and ref["object"]["sha"]==commit, "exact lightweight tag does not identify this commit")


def prior_latest(tag, expected=None):
    item=api(BASE+"/releases/latest")
    require(item["draft"] is False and item["prerelease"] is False and positive(item["id"])
        and semver(item["tag_name"])<semver(tag), "refusing to replace current/newer stable release")
    pair=(item["id"],item["tag_name"])
    require(expected is None or pair==expected, "previous Latest identity changed")
    return pair


def current(tag, commit, prior=None):
    main=api(BASE+"/git/ref/heads/main")
    require(main["ref"]=="refs/heads/main" and main["object"]["type"]=="commit"
        and main["object"]["sha"]==commit, "main has advanced")
    exact_tag(tag,commit)
    prior_latest(tag,prior)


def output(**values):
    with open(os.environ["GITHUB_OUTPUT"], "a") as f:
        for key, value in values.items():
            f.write(f"{key}={value}\n")


def validate_bytes(assets, files):
    for name, file in files.items():
        b = file.read_bytes()
        require(len(b) == assets[name]["size"] and sha(b) == assets[name]["sha256"], "release bytes mismatch: " + name)


def recheck_draft(tag, commit, release_id, names, prior_latest_pair=None):
    require(positive(release_id), "invalid draft release ID")
    current(tag, commit, prior_latest_pair)
    release = api(f"{BASE}/releases/{release_id}")
    other = exact_release(tag)
    require(other is not None and other["id"] == release_id, "release tag no longer identifies this draft")
    actual = draft_state(release, tag, commit, names, release_id)
    require(draft_state(other, tag, commit, names, release_id) == actual, "inconsistent release snapshots")
    return actual


def upload_asset(release_id, name, path):
    # Upload only to the reviewed numeric ID; never follow a mutable tag or URL
    # returned by GitHub. Refuse redirects, duplicates, or mismatching response.
    import urllib.parse
    import urllib.request
    require(positive(release_id) and re.fullmatch(r"[A-Za-z0-9._-]+", name), "invalid upload target")
    raw = path.read_bytes()
    require(0 < len(raw) <= MAX_INSTALLER, "invalid asset bytes")
    class DenyRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            raise ValueError("unexpected upload redirect")
    url = f"https://uploads.github.com/{BASE}/releases/{release_id}/assets?"+urllib.parse.urlencode({"name":name})
    req = urllib.request.Request(url, data=raw, method="POST", headers={
        "Authorization": "Bearer "+os.environ["GH_TOKEN"],
        "Content-Type":"application/octet-stream", "Accept":"application/vnd.github+json",
        "X-GitHub-Api-Version":"2022-11-28", "User-Agent":"native-clip-release"})
    with urllib.request.build_opener(DenyRedirect()).open(req, timeout=120) as response:
        require(response.status == 201, "unexpected asset upload status")
        payload = response.read(64*1024+1)
        require(len(payload)<=64*1024, "overlarge upload receipt")
    uploaded = asset_map({"assets":[decode(payload)]},[name])[name]
    require(uploaded["size"]==len(raw) and uploaded["sha256"]==sha(raw), "upload receipt bytes mismatch")
    return uploaded


def attach_exact(tag, commit, release_id, prior, paths, prior_latest_pair=None):
    # Check before and after *each* POST; on a 422 or any mismatch leave the
    # draft untouched from that point onward instead of clobbering/deleting.
    require(not set(prior).intersection(paths), "refusing to overwrite release asset")
    expected = dict(prior)
    for name, path in paths.items():
        require(recheck_draft(tag,commit,release_id,list(expected),prior_latest_pair)==expected, "draft changed before upload")
        expected[name] = upload_asset(release_id,name,path)
        require(recheck_draft(tag,commit,release_id,list(expected),prior_latest_pair)==expected, "draft changed after upload")
    return expected


def prepare():
    commit, rid, attempt = identity()
    ver = version()
    tag = "v" + ver
    files = expected_names(ver)
    found = exact_release(tag)
    if found is not None and found["draft"] is False:
        require(found["prerelease"] is False, "existing tag is not stable")
        asset_map(found, files + [MANIFEST, BUNDLE])
        print("Existing stable release with the expected asset names; no metadata or asset was changed.")
        output(proceed="false")
        return
    main=api(BASE+"/git/ref/heads/main")
    require(main["ref"]=="refs/heads/main" and main["object"]["type"]=="commit"
        and main["object"]["sha"]==commit, "main advanced before draft")
    previous=prior_latest(tag)
    for name in installers(ver):
        dest = Path("publish") / name
        if name == installers(ver)[1]:
            (Path("publish/stable") / name).rename(dest)
        b = dest.read_bytes()
        require(0 < len(b) <= MAX_INSTALLER, "empty/overlarge installer")
        expected = Path("checks") / ("preview.sha256" if name == installers(ver)[0] else "inno.sha256")
        require(sha(b) == expected.read_text().strip().lower(), "wrong package from artifact")
        (Path("publish") / (name + ".sha256")).write_text(f"{sha(b)}  {name}\n")
    require(sha((Path("publish") / installers(ver)[0]).read_bytes()) != sha((Path("publish") / installers(ver)[1]).read_bytes()), "setup families must differ")
    paths = {n: Path("publish") / n for n in files}
    notes = Path("release-notes") / (tag + ".md")
    require(notes.is_file() and any(line.startswith(("- ", "* ")) for line in notes.read_text().splitlines()), "release notes missing")
    # Only create a tag if it is absent. Never force-move an existing tag.
    refs = page(BASE + "/git/matching-refs/tags/" + tag)
    matching = [r for r in refs if r["ref"] == "refs/tags/" + tag]
    require(len(matching) <= 1, "duplicate tag")
    if not matching:
        api(BASE + "/git/refs", "--method", "POST", "-f", "ref=refs/tags/" + tag, "-f", "sha=" + commit)
    current(tag, commit, previous)
    if found is None:
        found = api(BASE + "/releases", "--method", "POST", "-f", "tag_name="+tag,
            "-f", "target_commitish="+commit, "-f", "name=Clip "+ver, "-F", f"body=@{notes}",
            "-F", "draft=true", "-F", "prerelease=false")
        release_id=found["id"]
        require(draft_state(found,tag,commit,[],release_id)=={}, "new draft is not empty")
        assets=attach_exact(tag,commit,release_id,{},paths,previous)
    else:
        release_id=found["id"]
        assets=draft_state(found,tag,commit,files,release_id)
    validate_bytes(assets, paths)
    require(recheck_draft(tag,commit,release_id,files,previous)==assets, "draft changed before receipt")
    data = dict(schema="native.clip.release-draft.v1", repo=REPO, commit=commit, tag=tag, run=rid,
                attempt=attempt, release_id=found["id"], previous_id=previous[0], previous_tag=previous[1], assets=assets)
    raw = (json.dumps(data, sort_keys=True, separators=(",", ":")) + "\n").encode()
    Path(RECEIPT).write_bytes(raw)
    staged=Path("native-binding-stage");staged.mkdir()
    stage_raw=stage_document(data)
    (staged/STAGE).write_bytes(stage_raw)
    native=installers(ver)[0]
    for name in (native,native+".sha256"):
        (staged/name).write_bytes(paths[name].read_bytes())
    # Caller stage only transfers native setup; no credentials or other input.
    validate_stage({n:(staged/n).read_bytes() for n in (STAGE,native,native+".sha256")},data)
    output(proceed="true", receipt_sha=sha(raw), stage_receipt_sha=sha(stage_raw), release_id=found["id"])


def stage_document(receipt):
    require(positive(receipt["release_id"]) and positive(receipt["previous_id"])
        and receipt["release_id"]!=receipt["previous_id"]
        and semver(receipt["previous_tag"])<semver(receipt["tag"]), "invalid staged previous Latest")
    rows=[dict(id=v["id"],name=n,size=v["size"],digest="sha256:"+v["sha256"],state="uploaded")
        for n,v in sorted(receipt["assets"].items())]
    require(asset_map({"assets":rows},expected_names(receipt["tag"][1:]))==receipt["assets"], "invalid stage asset rows")
    exact={k:receipt[k] for k in ("commit","tag","run","attempt","release_id","previous_id","previous_tag")}
    exact["assets"]=rows
    doc=dict(schema="native.binding-stage.v1",repository_id=RID,component="native.clip",receipt=exact)
    return (json.dumps(doc,sort_keys=True,separators=(",",":"))+"\n").encode()


def validate_stage(staged,receipt):
    native=installers(receipt["tag"][1:])[0]
    require(set(staged)=={STAGE,native,native+".sha256"}, "unexpected stage archive contents")
    require(0<len(staged[STAGE])<=16384 and 0<len(staged[native+".sha256"])<=256
        and 0<len(staged[native])<=MAX_INSTALLER, "oversize stage contents")
    require(staged[STAGE]==stage_document(receipt), "stage receipt differs from numeric draft receipt")
    for n in (native,native+".sha256"):
        data=staged[n];a=receipt["assets"][n]
        require(len(data)==a["size"] and sha(data)==a["sha256"], "stage bytes mismatch")
    require(staged[native+".sha256"]==f"{receipt['assets'][native]['sha256']}  {native}\n".encode(), "stage sidecar mismatch")


def draft_asset_bytes(asset):
    require(positive(asset["id"]) and positive(asset["size"]) and asset["size"]<=MAX_INSTALLER
        and hex64(asset["sha256"]), "invalid draft asset record")
    # Release assets explicitly negotiate octet-stream (unlike Actions ZIP).
    raw=run("gh","api","-H","Accept: application/octet-stream",f"{BASE}/releases/assets/{asset['id']}")
    require(len(raw)==asset["size"] and sha(raw)==asset["sha256"], "draft asset bytes mismatch")
    return raw


def verify_actual_draft_bytes(receipt,staged):
    native=installers(receipt["tag"][1:])[0]
    for n in installers(receipt["tag"][1:]):
        raw=draft_asset_bytes(receipt["assets"][n])
        side=draft_asset_bytes(receipt["assets"][n+".sha256"])
        require(side==f"{receipt['assets'][n]['sha256']}  {n}\n".encode(), "actual draft sidecar mismatch")
        if n==native:
            require(raw==staged[n] and side==staged[n+".sha256"], "actual draft differs from independently installed stage")


def download_zip(aid, digest, name, entries, commit, rid, limit=256*1024):
    require(positive(aid) and hex64(digest), "invalid immutable artifact output")
    a = api(f"{BASE}/actions/artifacts/{aid}")
    w = a["workflow_run"]
    require(a["id"] == aid and a["name"] == name and a["expired"] is False
            and 0 < a["size_in_bytes"] <= limit and a["digest"] == "sha256:" + digest
            and w["id"] == rid and w["repository_id"] == RID and w["head_repository_id"] == RID
            and w["head_branch"] == "main" and w["head_sha"] == commit,
            "artifact identity mismatch")
    raw = actions_zip(aid)
    require(len(raw) == a["size_in_bytes"] and sha(raw) == digest, "artifact archive SHA mismatch")
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(sorted(z.namelist()) == sorted(entries), "unexpected archive entries")
        require(sum(i.file_size for i in z.infolist())<=limit, "overlarge expanded artifact")
        for info in z.infolist():
            require(not info.is_dir() and not info.flag_bits & 1
                and stat.S_IFMT(info.external_attr >> 16) in (0,stat.S_IFREG)
                and 0 < info.file_size <= limit, "invalid archive file")
        return {n: z.read(n) for n in entries}


def verify_manifest(raw, receipt, commit, rid, attempt):
    doc = decode(raw)
    require(set(doc) == {"schema", "sdk_rev", "bridge_rev", "proof"}
            and doc["schema"] == "native.binding-release.v1" and hex40(doc["sdk_rev"]) and hex40(doc["bridge_rev"]), "manifest schema mismatch")
    p = doc["proof"]
    require(set(p) == set("component protocol repo repo_id release_id tag commit prerelease family arp publisher asset asset_id asset_bytes asset_sha256 exe exe_bytes exe_sha256 attestation_run attestation_attempt attestation_job attestation_artifact attestation_sha256 stage_job stage_artifact stage_sha256 stage_receipt_sha256".split()), "unexpected proof fields")
    tag = receipt["tag"]
    name = installers(tag[1:])[0]
    asset = receipt["assets"][name]
    exact = dict(component="native.clip", protocol="windows.clipboard.sync.v1", repo=REPO, repo_id=RID,
        release_id=receipt["release_id"], tag=tag, commit=commit, prerelease=False, family="native-setup",
        arp="native.Clip.Preview_is1", publisher="native.", asset=name, asset_id=asset["id"],
        asset_bytes=asset["size"], asset_sha256=asset["sha256"], exe="Buffer.exe",
        attestation_run=rid, attestation_attempt=attempt)
    require(all(p.get(k) == v and type(p[k]) == type(v) for k,v in exact.items()), "manifest not for this exact draft")
    require(positive(p["exe_bytes"]) and p["exe_bytes"] <= MAX_INSTALLER and hex64(p["exe_sha256"])
            and positive(p["attestation_job"]) and positive(p["attestation_artifact"]) and hex64(p["attestation_sha256"])
            and positive(p["stage_job"]) and positive(p["stage_artifact"]) and hex64(p["stage_sha256"])
            and hex64(p["stage_receipt_sha256"]), "independent installed/stage evidence missing")
    return p


def check_verified(result, pin, commit, rid, attempt, manifest_sha):
    require(type(result) is list and len(result) == 1, "expected exactly one verified attestation")
    v = result[0]["verificationResult"]
    c = v["signature"]["certificate"]
    expected = dict(subjectAlternativeName=SIGNER+"@"+pin, buildSignerURI=SIGNER+"@"+pin,
        buildSignerDigest=pin, issuer=ISSUER, runnerEnvironment="github-hosted",
        sourceRepositoryURI="https://github.com/"+REPO, sourceRepositoryIdentifier=str(RID),
        sourceRepositoryOwnerURI="https://github.com/native-rs", sourceRepositoryOwnerIdentifier=str(OID),
        sourceRepositoryRef="refs/heads/main", sourceRepositoryDigest=commit, sourceRepositoryVisibilityAtSigning="public",
        buildTrigger="push", buildConfigURI=WORKFLOW, buildConfigDigest=commit,
        runInvocationURI=f"https://github.com/{REPO}/actions/runs/{rid}/attempts/{attempt}")
    require(all(c.get(k)==val for k,val in expected.items()), "verified signing certificate has wrong identity")
    s = v["statement"]
    require(s["_type"]=="https://in-toto.io/Statement/v1" and s["predicateType"]=="https://slsa.dev/provenance/v1"
            and s["subject"]==[{"name":MANIFEST,"digest":{"sha256":manifest_sha}}], "wrong signed statement/subject")
    require(any(t.get("type") == "Tlog" and t.get("uri") in ("https://rekor.sigstore.dev","https://log2025-1.rekor.sigstore.dev") and t.get("timestamp")
        for t in v["verifiedTimestamps"]), "no verified public signing timestamp")


def finalize():
    commit, rid, attempt = identity()
    env = os.environ
    pin = env["EXPECTED_SIGNER"]
    require(hex40(pin) and env["OBSERVED_SIGNER"] == pin, "signer is not the pinned SDK commit")
    # Attestation ID is a separate audit identifier; it does not replace cryptography.
    require(positive(int(env["ATTESTATION_ID"])), "missing signature audit ID")
    ver=version(); tag="v"+ver
    receipts = download_zip(int(env["DRAFT_ARTIFACT_ID"]), env["DRAFT_ARTIFACT_DIGEST"], f"clip-release-draft-receipt-attempt-{attempt}",
        [RECEIPT],commit,rid)
    receipt_raw = receipts[RECEIPT]
    require(sha(receipt_raw)==env["DRAFT_RECEIPT_SHA"], "draft receipt SHA mismatch")
    receipt=decode(receipt_raw)
    require(set(receipt)==set("schema repo commit tag run attempt release_id previous_id previous_tag assets".split())
        and receipt["schema"]=="native.clip.release-draft.v1" and receipt["repo"]==REPO and receipt["commit"]==commit
        and receipt["tag"]==tag and receipt["run"]==rid and receipt["attempt"]==attempt
        and receipt["release_id"]==int(env["DRAFT_RELEASE_ID"]), "old/foreign draft receipt")
    files=expected_names(ver)
    previous=(receipt["previous_id"],receipt["previous_tag"])
    def recheck(names):
        return recheck_draft(tag,commit,receipt["release_id"],names,previous)
    require(recheck(files)==receipt["assets"], "draft changed before signature verification")
    signed=download_zip(int(env["SIGNED_ARTIFACT_ID"]),env["SIGNED_ARTIFACT_DIGEST"],f"native-binding-signed-manifest-attempt-{attempt}",
        [MANIFEST,BUNDLE],commit,rid)
    require(sha(signed[MANIFEST])==env["MANIFEST_SHA"] and sha(signed[BUNDLE])==env["BUNDLE_SHA"], "signed file digest mismatch")
    proof=verify_manifest(signed[MANIFEST],receipt,commit,rid,attempt)
    native=installers(ver)[0]
    require(proof["stage_artifact"]==int(env["STAGE_ARTIFACT_ID"])
        and proof["stage_sha256"]==env["STAGE_ARTIFACT_DIGEST"]
        and proof["stage_receipt_sha256"]==env["STAGE_RECEIPT_SHA"], "signed stage references wrong caller artifact")
    stage=download_zip(proof["stage_artifact"],proof["stage_sha256"],f"native-binding-stage-attempt-{attempt}",
        [STAGE,native,native+".sha256"],commit,rid,limit=MAX_INSTALLER+65536)
    require(sha(stage[STAGE])==proof["stage_receipt_sha256"], "stage receipt SHA mismatch")
    validate_stage(stage,receipt)
    stage_jobs = [j for pg in decode(run("gh", "api", "--paginate", "--slurp",
        f"{BASE}/actions/runs/{rid}/attempts/{attempt}/jobs?per_page=100")) for j in pg["jobs"]
        if j["name"]=="prepare-draft"]
    require(len(stage_jobs)==1 and stage_jobs[0]["id"]==proof["stage_job"], "wrong stage job")
    sj=stage_jobs[0];sa=api(f"{BASE}/actions/artifacts/{proof['stage_artifact']}")
    require(sj["conclusion"]=="success" and sj["run_id"]==rid and sj["run_attempt"]==attempt
        and sj["head_sha"]==commit and "ubuntu-latest" in sj["labels"]
        and sj["started_at"]<=sa["created_at"]<=sj["completed_at"], "wrong stage artifact origin")
    require(recheck(files)==receipt["assets"], "draft changed before independently downloading bytes")
    verify_actual_draft_bytes(receipt,stage)
    require(recheck(files)==receipt["assets"], "draft changed during independent download")
    cargo=tomllib.loads(Path("Cargo.toml").read_text())
    mdoc=decode(signed[MANIFEST])
    require(mdoc["sdk_rev"]==cargo["dependencies"]["native-contracts"]["rev"]
        and mdoc["bridge_rev"]==cargo["target"]["cfg(windows)"]["dependencies"]["native-bridge"]["rev"],
        "manifest SDK/Bridge differs from the checked source")
    evidence=download_zip(proof["attestation_artifact"],proof["attestation_sha256"],f"native-binding-independent-installed-proof-attempt-{attempt}",
        ["native-preview-clean.json"],commit,rid,limit=65536)
    installed=decode(evidence["native-preview-clean.json"])
    require(installed["schema"]=="native.binding-evidence.v1" and installed["repository_id"]==RID
        and installed["component"]=="native.clip"
        and installed["source_commit"]==commit and installed["tag"]==tag and installed["scenario"]=="clean"
        and installed["platform"]=="windows-x64" and installed["sdk_rev"]==decode(signed[MANIFEST])["sdk_rev"]
        and installed["bridge_rev"]==decode(signed[MANIFEST])["bridge_rev"]
        and installed["packages"]==[dict(family="native-setup",asset_name=proof["asset"],asset_bytes=proof["asset_bytes"],
            asset_sha256=proof["asset_sha256"],installed_exe="Buffer.exe",installed_exe_bytes=proof["exe_bytes"],
            installed_exe_sha256=proof["exe_sha256"],arp_identity=proof["arp"],windows_run_id=rid)],
        "independent installed receipt mismatch")
    jobs = [j for pg in decode(run("gh", "api", "--paginate", "--slurp",
        f"{BASE}/actions/runs/{rid}/attempts/{attempt}/jobs?per_page=100")) for j in pg["jobs"]
        if j["name"]=="independently-installed" or j["name"].endswith(" / independently-installed")]
    require(len(jobs)==1 and jobs[0]["id"]==proof["attestation_job"], "wrong independent job identity")
    j=jobs[0]
    a=api(f"{BASE}/actions/artifacts/{proof['attestation_artifact']}")
    require(j["started_at"]<=a["created_at"]<=j["completed_at"], "proof created outside independent job")
    require(j["conclusion"]=="success" and j["run_id"]==rid and j["run_attempt"]==attempt
        and j["head_sha"]==commit and "windows-2025" in j["labels"]
        and (j["name"]=="independently-installed" or j["name"].endswith(" / independently-installed")), "wrong independent test job")
    with tempfile.TemporaryDirectory() as tmp:
        d=Path(tmp)
        for n,b in signed.items():
            (d/n).write_bytes(b)
        m,b=d/MANIFEST,d/BUNDLE
        result=decode(run("gh","attestation","verify",str(m),"--bundle",str(b),"--repo",REPO,
            "--cert-identity",SIGNER+"@"+pin,"--signer-digest",pin,"--source-ref","refs/heads/main",
            "--source-digest",commit,"--cert-oidc-issuer",ISSUER,"--deny-self-hosted-runners","--format","json"))
        check_verified(result,pin,commit,rid,attempt,env["MANIFEST_SHA"])
        require(recheck(files)==receipt["assets"],"draft changed during verification")
        attached=attach_exact(tag,commit,receipt["release_id"],receipt["assets"],{MANIFEST:m,BUNDLE:b},previous)
        require({n:attached[n] for n in files}==receipt["assets"],"original installers changed after attach")
        validate_bytes(attached,{MANIFEST:m,BUNDLE:b})
        # Final prepublication validation uses the *same* exact draft ID.
        require(recheck(files+[MANIFEST,BUNDLE])==attached,"draft changed before promotion")
        verify_actual_draft_bytes(receipt,stage)
        require(recheck(files+[MANIFEST,BUNDLE])==attached,"draft changed while rechecking bytes")
        api(f"{BASE}/releases/{receipt['release_id']}", "--method","PATCH","-F","draft=false","-F","prerelease=false","-f","make_latest=true")
    for _ in range(5):
        released=api(f"{BASE}/releases/{receipt['release_id']}")
        latest=api(BASE+"/releases/latest")
        if released["draft"] is False and latest["id"]==receipt["release_id"]: break
        time.sleep(2)
    def public_match(r):
        return r["id"]==receipt["release_id"] and r["draft"] is False and r["prerelease"] is False \
            and r["tag_name"]==tag and r["target_commitish"]==commit \
            and type(r["published_at"]) is str and bool(r["published_at"]) \
            and asset_map(r,files+[MANIFEST,BUNDLE])==attached
    require(public_match(released) and public_match(latest), "public release mismatch")
    mapped=exact_release(tag)
    require(mapped is not None and public_match(mapped), "published release identity mismatch")
    exact_tag(tag,commit)
    out=dict(tag=tag,release_id=receipt["release_id"],assets=attached)
    Path("clip-signed-public-receipt.json").write_text(json.dumps(out,sort_keys=True)+"\n")
    print("Verified stable signed release",tag,receipt["release_id"])


def verify_public():
    import urllib.error
    import urllib.parse
    import urllib.request
    receipt=decode(Path("clip-signed-public-receipt.json").read_bytes())
    tag=receipt["tag"]
    semver(tag)
    require(sorted(receipt["assets"])==sorted(expected_names(tag[1:])+[MANIFEST,BUNDLE]),"missing public file")
    class Redirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            u=urllib.parse.urlsplit(newurl)
            require(u.scheme=="https" and u.hostname in {"github.com","release-assets.githubusercontent.com",
                "objects.githubusercontent.com","github-releases.githubusercontent.com"} and not u.username
                and not u.password and not u.port, "unexpected public asset redirect")
            return super().redirect_request(req,fp,code,msg,headers,newurl)
    opener=urllib.request.build_opener(Redirect())
    for name,expected in receipt["assets"].items():
        require(positive(expected["size"]) and expected["size"]<=MAX_INSTALLER and hex64(expected["sha256"]),"bad public receipt")
        url=f"https://github.com/{REPO}/releases/download/{tag}/{name}"
        for attempt in range(5):
            try:
                h=hashlib.sha256(); n=0
                req=urllib.request.Request(url,headers={"User-Agent":"native-clip-public-verification"})
                with opener.open(req,timeout=60) as response:
                    while chunk:=response.read(64*1024):
                        n+=len(chunk)
                        require(n<=expected["size"],"published asset too large")
                        h.update(chunk)
                require(n==expected["size"] and h.hexdigest()==expected["sha256"],"public download mismatch: "+name)
                break
            except (urllib.error.URLError,TimeoutError):
                if attempt==4: raise
                time.sleep(2)
        print("Verified anonymous public asset",name,expected["sha256"])


if __name__ == "__main__":
    require(len(sys.argv)==2 and sys.argv[1] in ("prepare","finalize","verify-public"),"expected release operation")
    {"prepare":prepare,"finalize":finalize,"verify-public":verify_public}[sys.argv[1]]()
