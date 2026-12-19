#!/usr/bin/env python3
"""Checks supabase/functions/_shared/webpush.ts against an independent implementation of the standards:
the payload it encrypts must decrypt per RFC 8291 with the subscriber's keys, and its VAPID header must be a valid
ES256 JWT (RFC 8292) for the push service origin. Also sends to a local HTTP server to check the request headers.

Needs: tsc, node 20+, python cryptography.   Usage: python3 tests/push/webpush_roundtrip.py
"""
import base64, hashlib, hmac, json, os, subprocess, sys, tempfile, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

ROOT = Path(__file__).resolve().parents[2]
b64u = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=").decode()
unb64u = lambda s: base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
raw = lambda pub: pub.public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
H = lambda k, d: hmac.new(k, d, hashlib.sha256).digest()
fails = []
def check(label, ok):
    print(("ok   " if ok else "FAIL ") + label); ok or fails.append(label)

# subscriber (browser) keys and the sender's VAPID keys
ua = ec.generate_private_key(ec.SECP256R1()); auth = os.urandom(16)
vapid = ec.generate_private_key(ec.SECP256R1())
vapid_pub, vapid_d = raw(vapid.public_key()), vapid.private_numbers().private_value.to_bytes(32, "big")

received = {}
class Sink(BaseHTTPRequestHandler):
    def do_POST(self):
        received["headers"] = dict(self.headers); received["body"] = self.rfile.read(int(self.headers["Content-Length"]))
        self.send_response(201); self.end_headers()
    def log_message(self, *a): pass
srv = HTTPServer(("127.0.0.1", 0), Sink); threading.Thread(target=srv.serve_forever, daemon=True).start()
endpoint = f"http://127.0.0.1:{srv.server_port}/push/abc"

with tempfile.TemporaryDirectory() as tmp:
    (Path(tmp) / "tsconfig.json").write_text(json.dumps({"compilerOptions": {"target": "ES2022", "module": "ES2022", "lib": ["ES2022", "DOM"],
        "strict": True, "outDir": tmp, "rootDir": str(ROOT / "supabase/functions/_shared"), "skipLibCheck": True}, "files": [str(ROOT / "supabase/functions/_shared/webpush.ts")]}))
    subprocess.run(os.environ.get("TSC", "tsc").split() + ["-p", str(Path(tmp) / "tsconfig.json")], check=True)
    js = next(Path(tmp).rglob("webpush.js"))
    js.rename(Path(tmp) / "webpush.mjs")
    runner = Path(tmp) / "run.mjs"
    runner.write_text("""
import { encryptPayload, vapidAuthorization, sendPush } from './webpush.mjs';
const [p256dh, auth, pub, priv, endpoint] = process.argv.slice(2);
const v = { publicKey: pub, privateKey: priv, subject: 'https://example.org/portfolio' };
const body = await encryptPayload(p256dh, auth, new TextEncoder().encode(JSON.stringify({ title: 'Dr. Ana requests a Mini-CEX', url: '#/evaluate/x' })));
const authz = await vapidAuthorization('https://fcm.googleapis.com/fcm/send/xyz', v);
const status = await sendPush({ endpoint, p256dh, auth, payload: { title: 'sent' } }, v);
console.log(JSON.stringify({ body: Buffer.from(body).toString('base64'), authz, status }));
""")
    out = json.loads(subprocess.run(["node", str(runner), b64u(raw(ua.public_key())), b64u(auth), b64u(vapid_pub), b64u(vapid_d), endpoint],
                                    check=True, capture_output=True, text=True).stdout)

def decrypt(body):
    salt, rs, idlen = body[:16], int.from_bytes(body[16:20], "big"), body[20]
    as_pub = body[21:21 + idlen]; ct = body[21 + idlen:]
    ecdh = ua.exchange(ec.ECDH(), ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), as_pub))
    ikm = H(H(auth, ecdh), b"WebPush: info\x00" + raw(ua.public_key()) + as_pub + b"\x01")
    prk = H(salt, ikm)
    cek, nonce = H(prk, b"Content-Encoding: aes128gcm\x00\x01")[:16], H(prk, b"Content-Encoding: nonce\x00\x01")[:12]
    plain = AESGCM(cek).decrypt(nonce, ct, None)
    return rs, plain

rs, plain = decrypt(base64.b64decode(out["body"]))
check("payload decrypts per RFC 8291 with the subscriber's keys", plain.endswith(b"\x02") and json.loads(plain[:-1])["title"] == "Dr. Ana requests a Mini-CEX")
check("record size header is 4096", rs == 4096)

t = out["authz"].split("t=")[1].split(",")[0]; k = out["authz"].split("k=")[1]
h, c, s = t.split(".")
claims = json.loads(unb64u(c))
sig = unb64u(s); der = encode_dss_signature(int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big"))
try:
    vapid.public_key().verify(der, f"{h}.{c}".encode(), ec.ECDSA(hashes.SHA256())); valid = True
except Exception:
    valid = False
check("VAPID JWT is ES256-signed by the sender's key", valid and json.loads(unb64u(h))["alg"] == "ES256")
check("VAPID audience is the push service origin and expiry is within 24 h",
      claims["aud"] == "https://fcm.googleapis.com" and 0 < claims["exp"] - __import__("time").time() <= 86400 and claims["sub"].startswith("https://"))
check("VAPID header carries the public key", k == b64u(vapid_pub))
hd = received.get("headers", {})
check("push request uses aes128gcm, a TTL and the VAPID header", out["status"] == 201 and hd.get("Content-Encoding") == "aes128gcm"
      and hd.get("TTL") == "86400" and hd.get("Authorization", "").startswith("vapid t="))
_, plain2 = decrypt(received["body"])
check("the body sent to the push service decrypts to the payload", json.loads(plain2[:-1]) == {"title": "sent"})
print(f"{7 - len(fails)} passed, {len(fails)} failed"); sys.exit(1 if fails else 0)
