import hashlib, json, os, re, subprocess
from pathlib import Path
families={"inno":"Clip-Setup-0.9.8.exe","native-setup":"Clip-Preview-Setup-0.9.8-x64.exe"}
origin="native-rs/clip"
version="0.9.8"
tag="v"+version
commit="d7bedbca1e9c295ab5231d61ae3f1fed7e1924fb"
run=50475085153
rid=1491166842
oldtag="v0.9.7"
old="e5fd8bc5c5ff268da3302c15f636cd449a28b0ac"
bridge="9e259f8dda250699f5ff937f9549b802e9d83e2e"
sdk="20a032efec294e3efb025d9d46b6d5470c52b8b6"
exe_name="Buffer.exe"

# Only public URL access, no Authorization, account, cookies, or inherited curl config.
env=dict(os.environ)
for private in ("GITHUB_TOKEN", "GH_TOKEN", "CURL_HOME", "GITHUB_WORKSPACE"):
    env.pop(private, None)
def fetch(url, path):
    subprocess.run(["curl","-q","--fail","--silent","--show-error","--location",
                    "--proto","=https","--proto-redir","=https","--max-time","120",
                    "--retry","3","--output",str(path),url],check=True,env=env)
def digest(path):
    with path.open("rb") as f: return hashlib.file_digest(f,"sha256").hexdigest()
output=Path("published-binding-receipt")
output.mkdir(exist_ok=True)
api="https://api.github.com/repos/"+origin+"/"
for path,filename in (("releases/latest","latest.json"),("git/ref/tags/"+tag,"tag.json"),("git/ref/tags/"+oldtag,"previous.json")):
    fetch(api+path,output/filename)
rel=json.loads((output/"latest.json").read_text())
assert rel["tag_name"]==tag and rel["draft"] is False and rel["prerelease"] is False
assert json.loads((output/"tag.json").read_text())["object"]["sha"]==commit
assert json.loads((output/"previous.json").read_text())["object"]["sha"]==old
assets={x["name"]:x for x in rel["assets"]}
assert set(assets)==set(families.values())|{v+".sha256" for v in families.values()}
verified=[]
for family,name in sorted(families.items()):
    candidates=list((Path("receipts")/family).glob("*.json"))
    assert len(candidates)==1, (family,candidates)
    proof=json.loads(candidates[0].read_text())
    assert proof["schema"]=="native.binding-evidence.v1" and proof["repository_id"]==rid
    assert proof["component"]=="native.clip" and proof["tag"]==tag and proof["source_commit"]==commit
    assert proof["bridge_rev"]==bridge and proof["sdk_rev"]==sdk and len(proof["packages"])==1
    row=proof["packages"][0]
    assert row["windows_run_id"]==run and row["family"]==family and row["asset_name"]==name
    assert row["installed_exe"]==exe_name and row["installed_exe_bytes"]>0
    assert re.fullmatch(r"[a-f0-9]{64}",row["installed_exe_sha256"]) and row["arp_identity"]
    a=assets[name]; b=assets[name+".sha256"]
    assert a["state"]==b["state"]=="uploaded"
    assert a["size"]==row["asset_bytes"] and a["digest"]=="sha256:"+row["asset_sha256"]
    url="https://github.com/"+origin+"/releases/download/"+tag+"/"+name
    assert a["browser_download_url"]==url and b["browser_download_url"]==url+".sha256"
    setup=Path(name); sumfile=Path(name+".sha256")
    fetch(url,setup); fetch(url+".sha256",sumfile)
    assert setup.stat().st_size==a["size"] and digest(setup)==row["asset_sha256"]
    assert sumfile.stat().st_size==b["size"] and "sha256:"+digest(sumfile)==b["digest"]
    fields=sumfile.read_text(encoding="ascii").strip().split()
    assert fields==[row["asset_sha256"],name] or fields==[row["asset_sha256"],"*"+name],fields
    setup.unlink(); sumfile.unlink()
    row["github_asset_id"]=a["id"]
    row["github_sha_asset_id"]=b["id"]
    row["github_sha_asset_digest"]=b["digest"]
    verified.append(row)
    print("VERIFIED_PUBLIC_BINDING "+json.dumps(row,sort_keys=True))
proof={"schema":"native.binding-evidence.v1","repository_id":rid,"component":"native.clip",
       "tag":tag,"source_commit":commit,"bridge_rev":bridge,"sdk_rev":sdk,
       "official_github_release_id":rel["id"], "platform":"windows-x64","packages":verified}
(output/"public-binding-evidence.json").write_text(json.dumps(proof,indent=2,sort_keys=True)+chr(10),encoding="utf-8")
print("Official regular Latest and prior tag verified anonymously:",tag,commit,rel["html_url"])
