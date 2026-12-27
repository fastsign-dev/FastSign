#!/usr/bin/env python3
"""Generates throwaway certificate fixtures for tools/cert-linux (never real certificates).

A test root stands in for Apple Root CA (passed to the intake as an extra trust root), a test "WWDR" issues the
leaves, and profiles are real CMS-signed plists like Apple's. Run: python3 -I tools/cert-linux/gen-fixtures.py
Output: tools/cert-linux/fixtures/ (gitignored). Needs openssl (3.4+ for -not_before) and zip.
"""
import base64, os, plistlib, shutil, subprocess, sys, uuid, zipfile
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "fixtures")
THIS = "00008110-000A1B2C3D4E5F01"      # the fake "this iPhone"
OTHER = "00008030-0000000000000002"
NOW = datetime.now(timezone.utc)


def run(*args, stdin=None):
    r = subprocess.run(args, cwd=OUT, input=stdin, capture_output=True)
    if r.returncode != 0:
        sys.exit(f"failed: {' '.join(args)}\n{r.stderr.decode()}")
    return r.stdout


def ts(d):
    return d.strftime("%Y%m%d%H%M%SZ")


def key(name, kind="rsa"):
    if kind == "ec":
        run("openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-out", f"{name}.key")
    else:
        run("openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", f"{name}.key")


def ca(name, cn, issuer=None):
    key(name)
    if issuer is None:
        run("openssl", "req", "-x509", "-new", "-key", f"{name}.key", "-subj", f"/CN={cn}/O=FastSign Test",
            "-days", "3650", "-out", f"{name}.pem",
            "-addext", "basicConstraints=critical,CA:true", "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    else:
        leaf(name, cn, issuer, ca_ext=True, new_key=False)


def leaf(name, cn, issuer, not_before=None, not_after=None, ca_ext=False, new_key=True, key_from=None):
    if new_key and key_from is None:
        key(name)
    k = f"{key_from or name}.key"
    run("openssl", "req", "-new", "-key", k, "-subj", f"/CN={cn}/OU=TEAMID0001/O=FastSign Test", "-out", f"{name}.csr")
    ext = f"{name}.ext"
    with open(os.path.join(OUT, ext), "w") as f:
        if ca_ext:
            f.write("basicConstraints=critical,CA:true\nkeyUsage=critical,keyCertSign,cRLSign\n")
        else:
            f.write("basicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\n"
                    "extendedKeyUsage=codeSigning\n"
                    "authorityInfoAccess=OCSP;URI:http://ocsp.invalid/test\n")
    nb = not_before or NOW - timedelta(days=1)
    na = not_after or NOW + timedelta(days=365)
    run("openssl", "x509", "-req", "-in", f"{name}.csr", "-CA", f"{issuer}.pem", "-CAkey", f"{issuer}.key",
        "-set_serial", str(int.from_bytes(os.urandom(8), "big")), "-not_before", ts(nb), "-not_after", ts(na),
        "-extfile", ext, "-out", f"{name}.pem")
    run("openssl", "x509", "-in", f"{name}.pem", "-outform", "DER", "-out", f"{name}.cer")
    if key_from:
        shutil.copy(os.path.join(OUT, f"{key_from}.key"), os.path.join(OUT, f"{name}.key"))


def der(name):
    with open(os.path.join(OUT, f"{name}.cer"), "rb") as f:
        return f.read()


def p12(out, name, password, *extra, chain=True):
    args = ["openssl", "pkcs12", "-export", "-inkey", f"{name}.key", "-in", f"{name}.pem",
            "-passout", f"pass:{password}", "-out", out, *extra]
    if chain:
        args[5:5] = ["-certfile", "wwdr.pem"]
    run(*args)


def profile(out, certs, devices=None, all_devices=False, get_task_allow=False, days=300, platform=("iOS",),
            app_id="TEAMID0001.*", name=None, signed=True, team="TEAMID0001", grants=None):
    pl = {
        "AppIDName": "Wildcard",
        "ApplicationIdentifierPrefix": [team],
        "CreationDate": (NOW - timedelta(days=1)).replace(tzinfo=None),
        "DeveloperCertificates": [der(c) for c in certs],
        "Entitlements": {"application-identifier": app_id, "get-task-allow": get_task_allow,
                         "com.apple.developer.team-identifier": team, "keychain-access-groups": [f"{team}.*"], **(grants or {})},
        "ExpirationDate": (NOW + timedelta(days=days)).replace(tzinfo=None),
        "Name": name or os.path.splitext(out)[0],
        "TeamIdentifier": [team],
        "TeamName": "FastSign Test Team",
        "TimeToLive": days,
        "UUID": str(uuid.uuid4()).upper(),
        "Version": 1,
    }
    if platform:
        pl["Platform"] = list(platform)
    if all_devices:
        pl["ProvisionsAllDevices"] = True
    if devices is not None:
        pl["ProvisionedDevices"] = devices
    raw = plistlib.dumps(pl, fmt=plistlib.FMT_XML)
    path = os.path.join(OUT, out)
    if not signed:
        with open(path, "wb") as f:
            f.write(raw)
        return
    with open(path + ".plist", "wb") as f:
        f.write(raw)
    run("openssl", "cms", "-sign", "-nodetach", "-binary", "-outform", "DER", "-signer", "signer.pem",
        "-inkey", "signer.key", "-certfile", "root.pem", "-in", out + ".plist", "-out", out)
    os.remove(path + ".plist")


def zip_(out, entries, password=None):
    """entries: [(name in zip, file in OUT or bytes)]"""
    def read(src):
        return src if isinstance(src, bytes) else open(os.path.join(OUT, src), "rb").read()
    path = os.path.join(OUT, out)
    if password:
        stage = os.path.join(OUT, "_stage")
        shutil.rmtree(stage, ignore_errors=True)
        os.makedirs(stage)
        for n, src in entries:
            dst = os.path.join(stage, n)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            open(dst, "wb").write(read(src))
        subprocess.run(["zip", "-q", "-r", "-P", password, path, "."], cwd=stage, check=True)
        shutil.rmtree(stage)
        return
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for n, src in entries:
            z.writestr(n, read(src))


def ocsp_responder(name, cn, eku):
    """A responder certificate issued by the test WWDR, with or without id-kp-OCSPSigning."""
    leaf(name, cn, "wwdr")
    ext = os.path.join(OUT, f"{name}.ext")
    with open(ext, "w") as f:
        f.write("basicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\n"
                + ("extendedKeyUsage=OCSPSigning\n" if eku else "extendedKeyUsage=codeSigning\n"))
    run("openssl", "req", "-new", "-key", f"{name}.key", "-subj", f"/CN={cn}/O=FastSign Test", "-out", f"{name}.csr")
    run("openssl", "x509", "-req", "-in", f"{name}.csr", "-CA", "wwdr.pem", "-CAkey", "wwdr.key", "-CAcreateserial",
        "-days", "30", "-extfile", f"{name}.ext", "-out", f"{name}.pem")


def ocsp_fixtures():
    """OCSP responses for distA, honest and hostile. Built with cryptography (throwaway keys only)."""
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.x509 import ocsp
    def cert(n):
        return x509.load_pem_x509_certificate(open(os.path.join(OUT, f"{n}.pem"), "rb").read())
    def pkey(n):
        return serialization.load_pem_private_key(open(os.path.join(OUT, f"{n}.key"), "rb").read(), None)
    ocsp_responder("ocspresp", "FastSign Test OCSP Responder", eku=True)
    ocsp_responder("ocspnoeku", "FastSign Test Not A Responder", eku=False)
    run("openssl", "req", "-x509", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", "evil.key", "-subj",
        "/CN=FastSign Test WWDR/O=FastSign Test", "-days", "30", "-out", "evil.pem")
    subject, issuer = cert("distA"), cert("wwdr")
    revoked_at = datetime(2026, 5, 29, 12, 0, tzinfo=timezone.utc)
    def resp(out, signer, status="good", this=None, nxt=None, about=None):
        """nxt: None means a day from now, False means no nextUpdate at all."""
        b = ocsp.OCSPResponseBuilder().add_response(
            cert=about or subject, issuer=issuer, algorithm=hashes.SHA1(),
            cert_status={"good": ocsp.OCSPCertStatus.GOOD, "revoked": ocsp.OCSPCertStatus.REVOKED,
                         "unknown": ocsp.OCSPCertStatus.UNKNOWN}[status],
            this_update=this or NOW - timedelta(hours=1),
            next_update=None if nxt is False else (nxt or NOW + timedelta(days=1)),
            revocation_time=revoked_at if status == "revoked" else None,
            revocation_reason=x509.ReasonFlags.key_compromise if status == "revoked" else None)
        b = b.responder_id(ocsp.OCSPResponderEncoding.HASH, cert(signer))
        if signer != "wwdr":
            b = b.certificates([cert(signer)])
        r = b.sign(pkey(signer), hashes.SHA256())
        open(os.path.join(OUT, out), "wb").write(r.public_bytes(serialization.Encoding.DER))
    resp("ocsp_good.der", "wwdr")                                   # signed by the issuer itself
    resp("ocsp_revoked.der", "wwdr", "revoked")
    resp("ocsp_unknown.der", "wwdr", "unknown")
    resp("ocsp_delegated.der", "ocspresp")                          # Apple's way: a responder cert the issuer made
    resp("ocsp_delegated_revoked.der", "ocspresp", "revoked")
    resp("ocsp_noeku.der", "ocspnoeku")                             # issued by WWDR but not for OCSP
    resp("ocsp_forged_good.der", "evil")                            # same name as WWDR, different key
    resp("ocsp_forged_revoked.der", "evil", "revoked")
    resp("ocsp_stale.der", "wwdr", this=NOW - timedelta(days=10), nxt=NOW - timedelta(days=3))
    resp("ocsp_future.der", "wwdr", this=NOW + timedelta(days=2), nxt=NOW + timedelta(days=3))
    resp("ocsp_no_next.der", "wwdr", nxt=False)                     # no nextUpdate: current by definition
    resp("ocsp_other_cert.der", "wwdr", about=cert("distB"))        # honest, but about someone else
    open(os.path.join(OUT, "ocsp_unauthorized.der"), "wb").write(
        ocsp.OCSPResponseBuilder.build_unsuccessful(ocsp.OCSPResponseStatus.UNAUTHORIZED).public_bytes(serialization.Encoding.DER))


TRIO_DEV = "development_0f1e2d3c-a01"
TRIO_DIST = "distribution_4b5a6978-b02"
TRIO_DIST2 = "distribution_8c9dab0e-c03"
# One password per certificate, with the characters that trip up a note reader: ":", "=", "#" and spaces.
TRIO_PW = {"dev": "Dv:7 q=2", "dist": "Ds#91=x", "dist2": "k9 z!m"}


def trio_fixtures():
    """One ZIP, three folders (a development certificate and two distribution ones, same team), one password note
    at the top. The note comes in the layouts people write, and the certificates in the mixes they get sold."""
    leaf("trioDev", "Apple Development: Trio Test (TEAMID0007)", "wwdr")
    leaf("trioDist", "iPhone Distribution: Trio Test (TEAMID0007)", "wwdr")
    leaf("trioDist2", "Apple Distribution: Trio Test (TEAMID0007)", "wwdr")
    leaf("trioDevOld", "Apple Development: Trio Test (TEAMID0007)", "wwdr",
         not_before=NOW - timedelta(days=400), not_after=NOW - timedelta(days=5))
    p12("trio_dev.p12", "trioDev", TRIO_PW["dev"])
    p12("trio_dist.p12", "trioDist", TRIO_PW["dist"])
    p12("trio_dist2.p12", "trioDist2", TRIO_PW["dist2"])
    p12("trio_dev_old.p12", "trioDevOld", TRIO_PW["dev"])
    p12("trio_dev_other.p12", "trioDev", "not in the note")
    shared = "Sh4red: pw"
    p12("trio_dev_shared.p12", "trioDev", shared)
    p12("trio_dist_shared.p12", "trioDist", shared)
    p12("trio_dist2_shared.p12", "trioDist2", shared)
    t = dict(team="TEAMID0007")
    profile("trio_dev.mobileprovision", ["trioDev"], devices=[THIS, OTHER], get_task_allow=True, **t)
    profile("trio_dev_away.mobileprovision", ["trioDev"], devices=[OTHER], get_task_allow=True, **t)
    profile("trio_dev_old.mobileprovision", ["trioDevOld"], devices=[THIS], get_task_allow=True, **t)
    profile("trio_dist.mobileprovision", ["trioDist"], devices=[THIS, OTHER], app_id="TEAMID0007.*", **t)
    profile("trio_dist2.mobileprovision", ["trioDist2"], devices=[THIS, OTHER], app_id="TEAMID0007.*", **t)
    profile("trio_dist_app.mobileprovision", ["trioDist"], devices=[THIS], app_id="TEAMID0007.com.example.trio", **t)
    profile("trio_dist_copy.mobileprovision", ["trioDist"], devices=[THIS, OTHER], app_id="TEAMID0007.*",
            name="trio_dist again", **t)

    def pack(out, note, dev=("trio_dev.p12", "trio_dev.mobileprovision"),
             dist=("trio_dist.p12", "trio_dist.mobileprovision"), dist2=("trio_dist2.p12", "trio_dist2.mobileprovision")):
        entries = [("Trio cert/password", note)] if note is not None else []
        for folder, (cert, prof) in [(TRIO_DEV, dev), (TRIO_DIST, dist), (TRIO_DIST2, dist2)]:
            entries += [(f"Trio cert/{folder}/{os.path.splitext(cert)[0]}.p12", cert),
                        (f"Trio cert/{folder}/{os.path.splitext(prof)[0]}.mobileprovision", prof)]
        zip_(out, entries)

    d, s, s2 = TRIO_PW["dev"], TRIO_PW["dist"], TRIO_PW["dist2"]
    layouts = {
        "names": f"{TRIO_DEV}: {d}\n{TRIO_DIST}: {s}\n{TRIO_DIST2}: {s2}\n",
        "labels": f"Certificate passwords\nDevelopment: {d}\nDistribution: {s}\nDistribution 2: {s2}\n",
        "equals": f"dev = {d}\ndist = {s}\ndist2 = {s2}\n",
        "dash": f"{TRIO_DEV} - {d}\n{TRIO_DIST} - {s}\n{TRIO_DIST2} - {s2}\n",
        "space": f"{TRIO_DEV} {d}\n{TRIO_DIST} {s}\n{TRIO_DIST2} {s2}\n",
        "nextline": f"Development password\n{d}\nDistribution password\n{s}\nDistribution 2 password\n{s2}\n",
        "bare": f"{d}\n{s}\n{s2}\n",
    }
    for name, text in layouts.items():
        pack(f"trio_{name}.zip", text.encode())
    names = layouts["names"]
    pack("trio_crlf.zip", names.replace("\n", "\r\n").encode())
    pack("trio_utf16.zip", names.encode("utf-16"))                   # Notepad's "Unicode": BOM, little-endian
    pack("trio_utf16be.zip", b"\xfe\xff" + names.encode("utf-16-be"))
    pack("trio_utf8bom.zip", b"\xef\xbb\xbf" + layouts["bare"].encode())
    pack("trio_shared.zip", f"Password: {shared}\n".encode(), dev=("trio_dev_shared.p12", "trio_dev.mobileprovision"),
         dist=("trio_dist_shared.p12", "trio_dist.mobileprovision"),
         dist2=("trio_dist2_shared.p12", "trio_dist2.mobileprovision"))
    pack("trio_shared_bare.zip", f"{shared}\n".encode(), dev=("trio_dev_shared.p12", "trio_dev.mobileprovision"),
         dist=("trio_dist_shared.p12", "trio_dist.mobileprovision"),
         dist2=("trio_dist2_shared.p12", "trio_dist2.mobileprovision"))
    # Mixes, all with the "names" note.
    pack("trio_same_cert.zip", names.encode(), dist2=("trio_dist.p12", "trio_dist_app.mobileprovision"))
    pack("trio_same_profile.zip", names.encode(), dist2=("trio_dist.p12", "trio_dist_copy.mobileprovision"))
    pack("trio_dev_away.zip", names.encode(), dev=("trio_dev.p12", "trio_dev_away.mobileprovision"))
    pack("trio_dev_expired.zip", names.encode(), dev=("trio_dev_old.p12", "trio_dev_old.mobileprovision"))
    pack("trio_dev_locked.zip", names.encode(), dev=("trio_dev_other.p12", "trio_dev.mobileprovision"))
    pack("trio_two_locked.zip", names.replace(d, "x").replace(s2, "y").encode(),
         dev=("trio_dev.p12", "trio_dev.mobileprovision"))
    pack("trio_no_note.zip", None)


def main():
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(OUT)

    # Trust: root (stands in for Apple Root CA), WWDR issues leaves, signer signs profiles.
    ca("root", "FastSign Test Root CA")
    ca("wwdr", "FastSign Test WWDR", issuer="root")
    leaf("signer", "FastSign Test Profile Signer", "root")

    # Leaves.
    leaf("distA", "iPhone Distribution: Test Seller A (TEAMID0001)", "wwdr")
    leaf("devA", "Apple Development: Test Seller A (TEAMID0001)", "wwdr")
    leaf("distB", "iPhone Distribution: Test Seller B (TEAMID0002)", "wwdr")
    leaf("renewedA", "iPhone Distribution: Test Seller A (TEAMID0001)", "wwdr", key_from="distA")
    leaf("expired", "iPhone Distribution: Expired Seller (TEAMID0003)", "wwdr",
         not_before=NOW - timedelta(days=400), not_after=NOW - timedelta(days=10))
    leaf("notyet", "iPhone Distribution: Future Seller (TEAMID0004)", "wwdr",
         not_before=NOW + timedelta(days=30), not_after=NOW + timedelta(days=400))
    leaf("soon", "iPhone Distribution: Soon Seller (TEAMID0006)", "wwdr",
         not_before=NOW - timedelta(days=360), not_after=NOW + timedelta(days=3))

    # .p12 files.
    p12("distA_1.p12", "distA", "1")
    p12("distA_rc2.p12", "distA", "rc2-secret", "-legacy", "-certpbe", "PBE-SHA1-RC2-40", "-keypbe", "PBE-SHA1-3DES")
    p12("distA_3des.p12", "distA", "3des-secret", "-legacy")
    p12("distA_locked.p12", "distA", "zq9-unknown")
    p12("distA_nochain.p12", "distA", "1", chain=False)
    p12("devA_empty.p12", "devA", "")
    p12("distB_tricky.p12", "distB", "Tr1cky!")
    p12("distB_1.p12", "distB", "1")
    p12("expired_1.p12", "expired", "1")
    p12("notyet_1.p12", "notyet", "1")
    p12("soon_1.p12", "soon", "1")
    run("openssl", "pkcs12", "-export", "-nokeys", "-in", "distA.pem", "-passout", "pass:1", "-out", "certonly.p12")
    # Key from devA, certificate from distA (as a loose cert): openssl refuses, so build it with cryptography.
    from cryptography.hazmat.primitives.serialization import pkcs12 as cp12, load_pem_private_key, BestAvailableEncryption
    from cryptography import x509
    k = load_pem_private_key(open(os.path.join(OUT, "devA.key"), "rb").read(), None)
    c = x509.load_pem_x509_certificate(open(os.path.join(OUT, "distA.pem"), "rb").read())
    open(os.path.join(OUT, "mismatch.p12"), "wb").write(
        cp12.serialize_key_and_certificates(b"bad", k, None, [c], BestAvailableEncryption(b"1")))
    # PEM bundles and text forms.
    pem = open(os.path.join(OUT, "distA.key"), "rb").read() + open(os.path.join(OUT, "distA.pem"), "rb").read()
    open(os.path.join(OUT, "distA_bundle.pem"), "wb").write(pem)
    run("openssl", "pkey", "-in", "distA.key", "-aes256", "-passout", "pass:pem-secret", "-out", "distA_enc.key")
    pem_enc = open(os.path.join(OUT, "distA_enc.key"), "rb").read() + open(os.path.join(OUT, "distA.pem"), "rb").read()
    open(os.path.join(OUT, "distA_enc.pem"), "wb").write(pem_enc)
    b64 = base64.encodebytes(open(os.path.join(OUT, "distA_1.p12"), "rb").read())
    open(os.path.join(OUT, "distA_p12_base64.txt"), "wb").write(b64)

    # Profiles.
    profile("adhocA.mobileprovision", ["distA"], devices=[THIS, OTHER])
    profile("adhocA_lower.mobileprovision", ["distA"], devices=[THIS.lower()])
    profile("devA.mobileprovision", ["devA"], devices=[THIS], get_task_allow=True)
    profile("entA.mobileprovision", ["distA"], all_devices=True)
    profile("storeA.mobileprovision", ["distA"])
    profile("expiredProfileA.mobileprovision", ["distA"], devices=[THIS], days=-10)
    profile("macA.mobileprovision", ["distA"], devices=[THIS], platform=("OSX",))
    profile("twoCerts.mobileprovision", ["distB", "distA"], devices=[THIS])
    profile("excludedA.mobileprovision", ["distA"], devices=[OTHER])
    profile("unsignedA.mobileprovision", ["distA"], devices=[THIS], signed=False)
    profile("adhocB.mobileprovision", ["distB"], devices=[THIS])
    profile("adhocB_excluded.mobileprovision", ["distB"], devices=[OTHER])
    profile("renewedA.mobileprovision", ["renewedA"], devices=[THIS])
    profile("expired.mobileprovision", ["expired"], devices=[THIS])
    profile("notyet.mobileprovision", ["notyet"], devices=[THIS])
    profile("soon.mobileprovision", ["soon"], devices=[THIS])
    profile("explicitA.mobileprovision", ["distA"], devices=[THIS], app_id="TEAMID0001.com.example.one")
    profile("adhocA_longer.mobileprovision", ["distA"], devices=[THIS], days=360)
    car = {"com.apple.developer.carplay-audio": True}
    profile("carA.mobileprovision", ["distA"], devices=[THIS], days=200, app_id="TEAMID0001.com.example.car", name="Car", grants=car)
    profile("carA_renewed.mobileprovision", ["distA"], devices=[THIS], days=350, app_id="TEAMID0001.com.example.car", name="Car", grants=car)
    profile("carA_wildcard.mobileprovision", ["distA"], devices=[THIS], days=200, name="Wildcard with Car", grants=car)
    profile("adhocA_edited.mobileprovision", ["distA"], devices=[THIS], name="adhocA", grants={"aps-environment": "production"})
    open(os.path.join(OUT, "garbage.mobileprovision"), "wb").write(os.urandom(3000))
    open(os.path.join(OUT, "garbage.p12"), "wb").write(os.urandom(3000))
    open(os.path.join(OUT, "photo.jpg"), "wb").write(b"\xff\xd8\xff\xe0" + os.urandom(5000))

    # ZIPs.
    p12("seller_dist.p12", "distA", "s3ller")
    p12("seller_dev.p12", "devA", "s3ller")
    zip_("seller.zip", [
        ("Cert Pack/dist/cert.p12", "seller_dist.p12"),
        ("Cert Pack/dist/adhoc.mobileprovision", "adhocA.mobileprovision"),
        ("Cert Pack/dev/cert.p12", "seller_dev.p12"),
        ("Cert Pack/dev/dev.mobileprovision", "devA.mobileprovision"),
        ("Cert Pack/password.txt", b"Thanks for your order!\nPassword: s3ller\n"),
        ("Cert Pack/readme.pdf", os.urandom(4000)),
        ("Cert Pack/logo.png", b"\x89PNG\r\n\x1a\n" + os.urandom(2000)),
        ("Cert Pack/.DS_Store", os.urandom(600)),
        ("__MACOSX/Cert Pack/dist/._cert.p12", os.urandom(300)),
        ("__MACOSX/Cert Pack/._password.txt", b"junk"),
    ])
    zip_("nested.zip", [("outer/inner.zip", "seller.zip"), ("outer/notes.txt", b"see inner zip")])
    zip_("encrypted.zip", [("cert.p12", "distA_1.p12"), ("cert.mobileprovision", "adhocA.mobileprovision")],
         password="zip-secret")
    zip_("profile_only.zip", [("cert.mobileprovision", "adhocA.mobileprovision"), ("readme.txt", b"hello")])
    zip_("p12_only.zip", [("cert.p12", "distA_1.p12")])
    p12("distA_hint.p12", "distA", "7788")
    zip_("folder_hint.zip", [("Pass 7788/cert.p12", "distA_hint.p12"),
                             ("Pass 7788/cert.mobileprovision", "adhocA.mobileprovision")])
    zip_("two_sellers.zip", [("a/cert.p12", "distA_1.p12"), ("a/a.mobileprovision", "adhocA.mobileprovision"),
                             ("b/cert.p12", "distB_1.p12"), ("b/b.mobileprovision", "adhocB.mobileprovision")])
    zip_("locked_dist.zip", [("dist/cert.p12", "distA_locked.p12"), ("dist/adhoc.mobileprovision", "adhocA.mobileprovision"),
                             ("dev/cert.p12", "devA_empty.p12"), ("dev/dev.mobileprovision", "devA.mobileprovision")])
    zip_("junk.zip", [("photo.jpg", "photo.jpg"), ("readme.txt", b"nothing here")])
    zip_("mismatch.zip", [("cert.p12", "distB_1.p12"), ("cert.mobileprovision", "adhocA.mobileprovision")])
    zip_("device_split.zip", [("dist/cert.p12", "distB_1.p12"), ("dist/x.mobileprovision", "adhocB_excluded.mobileprovision"),
                              ("dev/cert.p12", "devA_empty.p12"), ("dev/d.mobileprovision", "devA.mobileprovision")])
    zip_("rc2_pack.zip", [("cert.p12", "distA_rc2.p12"), ("cert.mobileprovision", "adhocA.mobileprovision"),
                          ("pw.txt", b"rc2-secret")])
    zip_("cer_only.zip", [("cert.cer", "distA.cer"), ("cert.mobileprovision", "adhocA.mobileprovision")])
    # Damaged: a valid zip cut short.
    data = open(os.path.join(OUT, "seller.zip"), "rb").read()
    open(os.path.join(OUT, "truncated.zip"), "wb").write(data[: len(data) // 2])
    # Same p12 twice and the same profile twice.
    zip_("duplicates.zip", [("cert.p12", "distA_1.p12"), ("copy/cert.p12", "distA_1.p12"),
                            ("a.mobileprovision", "adhocA.mobileprovision"), ("copy/a.mobileprovision", "adhocA.mobileprovision")])
    # An .esigncert is (reportedly) a ZIP.
    shutil.copy(os.path.join(OUT, "rc2_pack.zip"), os.path.join(OUT, "pack.esigncert"))

    trio_fixtures()
    ocsp_fixtures()

    for f in os.listdir(OUT):
        if f.endswith((".csr", ".ext", ".srl")):
            os.remove(os.path.join(OUT, f))
    with open(os.path.join(OUT, "THIS_UDID"), "w") as f:
        f.write(THIS)
    print(f"fixtures in {OUT}: {len(os.listdir(OUT))} files")


if __name__ == "__main__":
    main()
