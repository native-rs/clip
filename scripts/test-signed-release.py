"""Offline negative-policy tests. No network, signature, release mutation or token."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

spec=importlib.util.spec_from_file_location("release",Path(__file__).with_name("signed-release.py"))
r=importlib.util.module_from_spec(spec); spec.loader.exec_module(r)


class Gate(unittest.TestCase):
    def setUp(self):
        self.commit="a"*40; self.pin="b"*40
        self.tag="v0.9.11"; self.run=201; self.attempt=2
        files=r.expected_names("0.9.11")
        self.release={"id":100,"draft":True,"prerelease":False,"tag_name":self.tag,"target_commitish":self.commit,
            "assets":[dict(name=n,id=i+10,state="uploaded",size=i+100,digest="sha256:"+"c"*64) for i,n in enumerate(files)]}
        self.assets=r.draft_state(self.release,self.tag,self.commit,files)
        self.receipt=dict(tag=self.tag,release_id=100,assets=self.assets)
        f=r.installers("0.9.11")[0]; a=self.assets[f]
        p=dict(component="native.clip",protocol="windows.clipboard.sync.v1",repo=r.REPO,repo_id=r.RID,release_id=100,
            tag=self.tag,commit=self.commit,prerelease=False,family="native-setup",arp="native.Clip.Preview_is1",
            publisher="native.",asset=f,asset_id=a["id"],asset_bytes=a["size"],asset_sha256=a["sha256"],
            exe="Buffer.exe",exe_bytes=12345,exe_sha256="d"*64,attestation_run=self.run,attestation_attempt=self.attempt,
            attestation_job=1000,attestation_artifact=1001,attestation_sha256="e"*64)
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
            ("publisher","foreign"),("exe","wrong.exe"),("prerelease",True)]:
            m=copy.deepcopy(self.manifest);m["proof"][field]=value
            with self.subTest(field=field), self.assertRaises(ValueError): self.check_manifest(m)
        # Parser cannot accept duplicate keys or a test schema.
        with self.assertRaises(ValueError): r.decode(b'{"proof":0,"proof":1}')
        m=copy.deepcopy(self.manifest);m["schema"]="native.binding-signing-canary.v1"
        with self.assertRaises(ValueError): self.check_manifest(m)

    def test_draft_changes_fail_closed(self):
        for field,value in [("draft",False),("prerelease",True),("target_commitish","b"*40),("id",77)]:
            release=copy.deepcopy(self.release);release[field]=value
            with self.subTest(field=field), self.assertRaises(ValueError): r.draft_state(release,self.tag,self.commit,r.expected_names("0.9.11"),100)
        changed=copy.deepcopy(self.release);changed["assets"].append(changed["assets"][0])
        with self.assertRaises(ValueError): r.draft_state(changed,self.tag,self.commit,r.expected_names("0.9.11"),100)

    def test_verified_certificate_claims(self):
        h="a"*64
        result=[{"verificationResult":{"signature":{"certificate":self.cert},
            "statement":{"_type":"https://in-toto.io/Statement/v1","predicateType":"https://slsa.dev/provenance/v1",
                "subject":[{"name":r.MANIFEST,"digest":{"sha256":h}}]},
            "verifiedTimestamps":[{"type":"Tlog","uri":"https://rekor.sigstore.dev","timestamp":"2026-12-24T05:32:26Z"}]}}]
        r.check_verified(result,self.pin,self.commit,self.run,self.attempt,h)
        for key in self.cert:
            changed=copy.deepcopy(result);changed[0]["verificationResult"]["signature"]["certificate"][key]="wrong"
            with self.subTest(key=key),self.assertRaises(ValueError): r.check_verified(changed,self.pin,self.commit,self.run,self.attempt,h)
        changed=copy.deepcopy(result);changed[0]["verificationResult"]["statement"]["subject"][0]["name"]="canary.json"
        with self.assertRaises(ValueError): r.check_verified(changed,self.pin,self.commit,self.run,self.attempt,h)
        changed=copy.deepcopy(result);changed[0]["verificationResult"]["verifiedTimestamps"]=[]
        with self.assertRaises(ValueError): r.check_verified(changed,self.pin,self.commit,self.run,self.attempt,h)


if __name__=="__main__":
    unittest.main()
