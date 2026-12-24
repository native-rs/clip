"""Offline negative-policy tests. No network, signature, release mutation or token."""
import copy
import importlib.util
import json
import os
import tempfile
import urllib.request
from pathlib import Path
import unittest
from unittest.mock import MagicMock, patch

spec=importlib.util.spec_from_file_location("release",Path(__file__).with_name("signed-release.py"))
r=importlib.util.module_from_spec(spec); spec.loader.exec_module(r)


class Gate(unittest.TestCase):
    def setUp(self):
        self.commit="a"*40; self.pin="b"*40
        self.tag="v0.9.12"; self.run=201; self.attempt=2
        files=r.expected_names("0.9.12")
        self.release={"id":100,"draft":True,"prerelease":False,"tag_name":self.tag,"target_commitish":self.commit,
            "assets":[dict(name=n,id=i+10,state="uploaded",size=i+100,digest="sha256:"+"c"*64) for i,n in enumerate(files)]}
        self.assets=r.draft_state(self.release,self.tag,self.commit,files)
        self.receipt=dict(tag=self.tag,release_id=100,previous_id=77,previous_tag="v0.9.10",commit=self.commit,run=self.run,attempt=self.attempt,assets=self.assets)
        f=r.installers("0.9.12")[0]; a=self.assets[f]
        p=dict(component="native.clip",protocol="windows.clipboard.sync.v1",repo=r.REPO,repo_id=r.RID,release_id=100,
            tag=self.tag,commit=self.commit,prerelease=False,family="native-setup",arp="native.Clip.Preview_is1",
            publisher="native.",asset=f,asset_id=a["id"],asset_bytes=a["size"],asset_sha256=a["sha256"],
            exe="Buffer.exe",exe_bytes=12345,exe_sha256="d"*64,attestation_run=self.run,attestation_attempt=self.attempt,
            attestation_job=1000,attestation_artifact=1001,attestation_sha256="e"*64,
            stage_job=1002,stage_artifact=1003,stage_sha256="a"*64,stage_receipt_sha256="b"*64)
        self.manifest=dict(schema="native.binding-release.v1",sdk_rev="f"*40,bridge_rev="1"*40,proof=p)
        self.cert=dict(subjectAlternativeName=r.SIGNER+"@"+self.pin,buildSignerURI=r.SIGNER+"@"+self.pin,
            buildSignerDigest=self.pin,issuer=r.ISSUER,runnerEnvironment="github-hosted",
            sourceRepositoryURI="https://github.com/"+r.REPO,sourceRepositoryIdentifier=str(r.RID),
            sourceRepositoryOwnerURI="https://github.com/native-rs",sourceRepositoryOwnerIdentifier=str(r.OID),
            sourceRepositoryRef="refs/heads/main",sourceRepositoryDigest=self.commit,sourceRepositoryVisibilityAtSigning="public",
            buildTrigger="push",buildConfigURI=r.WORKFLOW,buildConfigDigest=self.commit,
            runInvocationURI=f"https://github.com/{r.REPO}/actions/runs/{self.run}/attempts/{self.attempt}")

    def check_manifest(self,m):
        return r.verify_manifest(json.dumps(m).encode(),self.receipt,self.commit,self.run,self.attempt)

    def test_exact_draft_policy(self):
        self.assertEqual(self.check_manifest(self.manifest),self.manifest["proof"])
        for field,value in [("repo_id",123),("repo","other/clip"),("tag","v0.9.10"),("commit","b"*40),
            ("release_id",99),("asset_id",88),("asset_sha256","0"*64),("asset_bytes",44),
            ("attestation_attempt",1),("attestation_run",200),("family","inno"),("protocol","other"),
            ("publisher","foreign"),("exe","wrong.exe"),("prerelease",True),("stage_job",0),("stage_artifact",0),("stage_sha256","invalid"),("stage_receipt_sha256","invalid")]:
            m=copy.deepcopy(self.manifest);m["proof"][field]=value
            with self.subTest(field=field), self.assertRaises(ValueError): self.check_manifest(m)
        # Parser cannot accept duplicate keys or a test schema.
        with self.assertRaises(ValueError): r.decode(b'{"proof":0,"proof":1}')
        m=copy.deepcopy(self.manifest);m["schema"]="native.binding-signing-canary.v1"
        with self.assertRaises(ValueError): self.check_manifest(m)

    def test_draft_changes_fail_closed(self):
        for field,value in [("draft",False),("prerelease",True),("target_commitish","b"*40),("id",77)]:
            release=copy.deepcopy(self.release);release[field]=value
            with self.subTest(field=field), self.assertRaises(ValueError): r.draft_state(release,self.tag,self.commit,r.expected_names("0.9.12"),100)
        changed=copy.deepcopy(self.release);changed["assets"].append(changed["assets"][0])
        with self.assertRaises(ValueError): r.draft_state(changed,self.tag,self.commit,r.expected_names("0.9.12"),100)


    def test_actions_zip_preserves_raw_archive_with_json_accept(self):
        raw=b"PK\x03\x04synthetic\x00\xff"
        with patch.object(r,"run",return_value=raw) as execute:
            self.assertEqual(r.actions_zip(1234),raw)
            execute.assert_called_once_with("gh","api","-H","Accept: application/vnd.github+json",
                r.BASE+"/actions/artifacts/1234/zip")
        with patch.object(r,"run") as execute,self.assertRaises(ValueError):
            r.actions_zip("1234")
        execute.assert_not_called()

    def stage_fixture(self):
        native,inno=r.installers(self.tag[1:])
        files={native:b"native setup fixture",inno:b"inno setup fixture"}
        for n,b in list(files.items()):
            files[n+".sha256"]=f"{r.sha(b)}  {n}\n".encode()
        receipt={**self.receipt,"assets":{n:dict(id=200+i,size=len(b),sha256=r.sha(b))
            for i,(n,b) in enumerate(files.items())}}
        staged={r.STAGE:r.stage_document(receipt),native:files[native],native+".sha256":files[native+".sha256"]}
        return receipt,staged,files

    def test_exact_three_entry_stage_and_previous_latest(self):
        receipt,staged,files=self.stage_fixture()
        r.validate_stage(staged,receipt)
        doc=r.decode(staged[r.STAGE])
        self.assertEqual(set(doc),{"schema","repository_id","component","receipt"})
        self.assertEqual(doc["repository_id"],r.RID)
        self.assertEqual(len(doc["receipt"]["assets"]),4)
        for key,bad in [("previous_id",receipt["release_id"]),("previous_tag",receipt["tag"])]:
            changed={**receipt,key:bad}
            with self.subTest(key=key),self.assertRaises(ValueError): r.stage_document(changed)
        native=r.installers(self.tag[1:])[0]
        for changed in [{**staged,native:b"other"}, {**staged,"extra.exe":b"x"},
                        {**staged,r.STAGE:staged[r.STAGE]+b" "},
                        {**staged,native+".sha256":b"bad"}]:
            with self.assertRaises(ValueError):r.validate_stage(changed,receipt)
        latest=dict(id=77,tag_name="v0.9.10",draft=False,prerelease=False)
        with patch.object(r,"api",return_value=latest):
            self.assertEqual(r.prior_latest(self.tag,(77,"v0.9.10")),(77,"v0.9.10"))
            with self.assertRaises(ValueError):r.prior_latest(self.tag,(78,"v0.9.10"))

    def test_redownload_every_numeric_draft_asset(self):
        receipt,staged,files=self.stage_fixture()
        lookup={v["id"]:files[k] for k,v in receipt["assets"].items()}
        def get(*args):
            self.assertEqual(args[:4],("gh","api","-H","Accept: application/octet-stream"))
            return lookup[int(args[4].split("/")[-1])]
        with patch.object(r,"run",side_effect=get) as fetch:
            r.verify_actual_draft_bytes(receipt,staged)
            self.assertEqual(fetch.call_count,4)
        inno=r.installers(self.tag[1:])[1];lookup[receipt["assets"][inno]["id"]]=b"changed"
        with patch.object(r,"run",side_effect=get),self.assertRaises(ValueError):
            r.verify_actual_draft_bytes(receipt,staged)

    def test_numeric_draft_and_exact_tag(self):
        def ref_for(path,*args,**kw):
            self.assertEqual(path,r.BASE+"/git/ref/tags/"+self.tag)
            return {"ref":"refs/tags/"+self.tag,"object":{"type":"commit","sha":self.commit}}
        with patch.object(r,"api",side_effect=ref_for): r.exact_tag(self.tag,self.commit)
        for ref in ({"ref":"refs/heads/"+self.tag,"object":{"type":"commit","sha":self.commit}},
                    {"ref":"refs/tags/"+self.tag,"object":{"type":"tag","sha":self.commit}},
                    {"ref":"refs/tags/"+self.tag,"object":{"type":"commit","sha":"b"*40}}):
            with patch.object(r,"api",return_value=ref),self.assertRaises(ValueError):
                r.exact_tag(self.tag,self.commit)
        # Replacing a release behind the same tag never changes the numeric
        # target; detection occurs before any write.
        replaced=copy.deepcopy(self.release);replaced["id"]=999
        with patch.object(r,"current"),patch.object(r,"api",return_value=self.release),patch.object(r,"exact_release",return_value=replaced),self.assertRaises(ValueError):
            r.recheck_draft(self.tag,self.commit,100,list(self.assets))

    def test_each_attachment_rechecked_no_clobber(self):
        uploaded=dict(id=500,size=123,sha256="9"*64)
        assets=dict(self.assets); updated={**assets,r.MANIFEST:uploaded}
        with patch.object(r,"recheck_draft",side_effect=[assets,updated]) as recheck,patch.object(r,"upload_asset",return_value=uploaded) as upload:
            self.assertEqual(r.attach_exact(self.tag,self.commit,100,assets,{r.MANIFEST:Path("manifest")}),updated)
            upload.assert_called_once_with(100,r.MANIFEST,Path("manifest"))
            self.assertEqual(recheck.call_args_list[0].args[2],100)
            self.assertEqual(recheck.call_args_list[1].args[2],100)
        changed={**assets,r.MANIFEST:dict(id=501,size=123,sha256="9"*64)}
        with patch.object(r,"recheck_draft",side_effect=[assets,changed]),patch.object(r,"upload_asset",return_value=uploaded) as upload,self.assertRaises(ValueError):
            r.attach_exact(self.tag,self.commit,100,assets,{r.MANIFEST:Path("manifest"),r.BUNDLE:Path("bundle")})
        upload.assert_called_once_with(100,r.MANIFEST,Path("manifest"))
        with patch.object(r,"upload_asset") as upload,self.assertRaises(ValueError):
            r.attach_exact(self.tag,self.commit,100,updated,{r.MANIFEST:Path("manifest")})
        upload.assert_not_called()


    def test_upload_uses_fixed_numeric_endpoint_no_redirect(self):
        raw=b"fixture manifest"
        response=MagicMock()
        response.status=201
        response.read.return_value=json.dumps({"name":r.MANIFEST,"state":"uploaded","size":len(raw),
            "digest":"sha256:"+r.sha(raw),"id":500}).encode()
        response.__enter__.return_value=response
        opener=MagicMock()
        opener.open.return_value=response
        with tempfile.TemporaryDirectory() as tmp:
            f=Path(tmp)/r.MANIFEST;f.write_bytes(raw)
            with patch.dict(os.environ,{"GH_TOKEN":"synthetic-not-a-credential"}), \
                patch.object(urllib.request,"build_opener",return_value=opener) as build:
                result=r.upload_asset(100,r.MANIFEST,f)
                self.assertEqual(result,dict(id=500,size=len(raw),sha256=r.sha(raw)))
                request=opener.open.call_args.args[0]
                self.assertEqual(request.full_url,"https://uploads.github.com/repos/native-rs/clip/releases/100/assets?name="+r.MANIFEST)
                self.assertEqual(request.get_method(),"POST")
                self.assertEqual(request.data,raw)
                with self.assertRaises(ValueError): build.call_args.args[0].redirect_request(None)
                # Response digest mismatch prevents even a subsequent upload.
                response.read.return_value=json.dumps({"name":r.MANIFEST,"state":"uploaded","size":len(raw),
                    "digest":"sha256:"+"0"*64,"id":500}).encode()
                with self.assertRaises(ValueError): r.upload_asset(100,r.MANIFEST,f)

    def test_verified_certificate_claims(self):
        h="a"*64
        result=[{"verificationResult":{"signature":{"certificate":self.cert},
            "statement":{"_type":"https://in-toto.io/Statement/v1","predicateType":"https://slsa.dev/provenance/v1",
                "subject":[{"name":r.MANIFEST,"digest":{"sha256":h}}]},
            "verifiedTimestamps":[{"type":"Tlog","uri":"https://rekor.sigstore.dev","timestamp":"2026-12-24T05:32:26Z"}]}}]
        r.check_verified(result,self.pin,self.commit,self.run,self.attempt,h)
        alternate=copy.deepcopy(result)
        alternate[0]["verificationResult"]["verifiedTimestamps"][0]["uri"]="https://log2025-1.rekor.sigstore.dev"
        r.check_verified(alternate,self.pin,self.commit,self.run,self.attempt,h)
        alternate[0]["verificationResult"]["verifiedTimestamps"][0]["uri"]="https://fake.rekor.sigstore.dev"
        with self.assertRaises(ValueError): r.check_verified(alternate,self.pin,self.commit,self.run,self.attempt,h)
        for key in self.cert:
            changed=copy.deepcopy(result);changed[0]["verificationResult"]["signature"]["certificate"][key]="wrong"
            with self.subTest(key=key),self.assertRaises(ValueError): r.check_verified(changed,self.pin,self.commit,self.run,self.attempt,h)
        changed=copy.deepcopy(result);changed[0]["verificationResult"]["statement"]["subject"][0]["name"]="canary.json"
        with self.assertRaises(ValueError): r.check_verified(changed,self.pin,self.commit,self.run,self.attempt,h)
        changed=copy.deepcopy(result);changed[0]["verificationResult"]["verifiedTimestamps"]=[]
        with self.assertRaises(ValueError): r.check_verified(changed,self.pin,self.commit,self.run,self.attempt,h)


if __name__=="__main__":
    unittest.main()
