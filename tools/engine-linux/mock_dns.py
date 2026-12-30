#!/usr/bin/env python3
"""A stand-in for dns.sideloading.net, measured from the real one: "allowed for 4 minutes" lasts 192 s,
asking again starts it over, blocked names answer 0.0.0.0 to be kept for 300 s, and lookups only work by GET.

usage: mock_dns.py [--port 48099] [--host 127.0.0.1] [--window 192] [--blocked-ttl 300]
UIDs starting with these behave badly: "slow" answers after 30 s, "down" 503, "portal" a Wi-Fi sign-in page (200),
"drop" hangs up. Prints one line per request."""
import argparse, base64, http.server, struct, time

ap = argparse.ArgumentParser()
ap.add_argument('--port', type=int, default=48099); ap.add_argument('--host', default='127.0.0.1')
ap.add_argument('--window', type=float, default=192); ap.add_argument('--blocked-ttl', type=int, default=300)
a = ap.parse_args()
allowed = {}
ALWAYS = {'ocsp.apple.com', 'certs.apple.com', 'crl.apple.com', 'valid.apple.com', 'appattest.apple.com'}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def say(self, status, body, kind='text/plain; charset=utf-8'):
        print(f'{time.strftime("%H:%M:%S")} {self.command} {self.path.split("?")[0]} {status}', flush=True)
        self.send_response(status); self.send_header('Content-Type', kind); self.send_header('Content-Length', str(len(body)))
        self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        part = self.path.split('/')
        if len(part) != 4 or part[1] != 'dynamic': return self.say(404, b'404 page not found\n')
        uid, what = part[2], part[3]
        if what == 'dns-query': return self.say(400, b'Failed to read body\n')
        if what != 'allowPPQ': return self.say(404, b'404 page not found\n')
        if uid.startswith('slow'): time.sleep(30)
        if uid.startswith('drop'): self.close_connection = True; return self.connection.close()
        if uid.startswith('down'): return self.say(503, b'down\n')
        if uid.startswith('portal'): return self.say(200, b'<html>Sign in to Wi-Fi</html>', 'text/html')
        allowed[uid] = time.monotonic()
        self.say(200, b'PPQ allowed for 4 minutes')
    def do_GET(self):
        path, _, query = self.path.partition('?')
        part = path.split('/')
        if path == '/state': return self.say(200, repr({u: round(time.monotonic() - t, 1) for u, t in allowed.items()}).encode())
        if len(part) != 4 or part[1] != 'dynamic' or part[3] != 'dns-query' or not query.startswith('dns='):
            return self.say(404, b'404 page not found\n')
        q = base64.urlsafe_b64decode(query[4:] + '=' * (-len(query[4:]) % 4))
        p, labels = 12, []
        while q[p]: labels.append(q[p + 1:p + 1 + q[p]].decode()); p += 1 + q[p]
        name, question = '.'.join(labels).lower(), q[12:p + 5]
        kind = struct.unpack('>H', q[p + 1:p + 3])[0]
        is_open = time.monotonic() - allowed.get(part[2], -1e9) < a.window
        blocked = name in ALWAYS or (name.endswith('ppq.apple.com') and not is_open)
        size = {1: 4, 28: 16}.get(kind)
        address = b'\0' * (size or 0) if blocked else (b'\x11' + b'\1' * ((size or 1) - 1))
        answer = b'\xc0\x0c' + struct.pack('>HHIH', kind, 1, a.blocked_ttl if blocked else 30, len(address)) + address if size else b''
        self.say(200, q[:2] + b'\x81\x80\0\1' + (b'\0\1' if size else b'\0\0') + b'\0\0\0\0' + question + answer, 'application/dns-message')

http.server.ThreadingHTTPServer((a.host, a.port), Handler).serve_forever()
