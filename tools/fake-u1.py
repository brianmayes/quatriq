#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""fake-u1.py [port]: a stand-in U1 on this Mac only, for trying Print, Pause and Stop without a printer. It answers with
a real U1's saved status, keeps what the app sends, and prints a line for each request. FAIL=upload|start|busy|dirty|nocheck|skip makes it say no, and FAIL=high starts with the plate already halfway up."""
import copy, email, email.policy, hashlib, json, os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
HERE = os.path.dirname(os.path.abspath(__file__))
STATE = json.load(open(HERE + '/../Tests/QuatriqCoreTests/Fixtures/u1-status.json')); S = STATE['result']['status']
S['print_stats'].update(state='standby', filename='', print_duration=0, message=''); FAIL = os.environ.get('FAIL', '')
S.setdefault('toolhead', {})['position'] = [5, 5, 200, 0]; S['toolhead']['homed_axes'] = 'xyz'; S['probe'] = {'last_z_result': 0.1}; S['defect_detection'] = {'main_enable': FAIL != 'nocheck', 'clean_bed': {'enable': True}}
if FAIL == 'busy': S['print_stats'].update(state='printing', filename='other.gcode')
files = {}
class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def say(self, code, body):
        d = json.dumps(body).encode(); self.send_response(code); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(d))); self.end_headers(); self.wfile.write(d)
    def do_GET(self):
        u = urlparse(self.path)
        if u.path == '/printer/objects/query': return self.say(200, STATE)
        if u.path == '/server/files/metadata': return self.say(200, {'result': {'estimated_time': 17000}})
        self.say(404, {'error': {'message': 'not here'}})
    def do_POST(self):
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        if u.path == '/server/files/upload':
            m = email.message_from_bytes(b'Content-Type: ' + self.headers['Content-Type'].encode() + b'\r\n\r\n' + body, policy=email.policy.HTTP)
            p = {x.get_param('name', header='content-disposition'): x for x in m.iter_parts()}
            d = p['file'].get_payload(decode=True); n = p['file'].get_filename()
            print('UPLOAD', repr(n), 'root', p['root'].get_content().strip(), len(d), 'bytes', hashlib.md5(d).hexdigest(), flush=True)
            if FAIL == 'upload': return self.say(507, {'error': {'message': 'the printer is out of space'}})
            files[n] = d; return self.say(201, {'item': {'path': n, 'root': 'gcodes'}, 'action': 'create_file'})
        print('POST', u.path, q, flush=True); ps = S['print_stats']
        if u.path == '/printer/print/start':
            if FAIL == 'start': return self.say(400, {'error': {'message': 'the lid is open'}})
            if q.get('filename') not in files: return self.say(404, {'error': {'message': 'no such file'}})
            ps.update(state='printing', filename=q['filename'], print_duration=60); ps['info'] = {'current_layer': 1, 'total_layer': 540}
        elif u.path == '/printer/print/pause': ps['state'] = 'paused'
        elif u.path == '/printer/print/resume': ps['state'] = 'printing'
        elif u.path == '/printer/print/cancel': ps['state'] = 'cancelled'
        elif u.path == '/printer/gcode/script' and 'DETECT_BED' in q.get('script', '') and FAIL == 'skip': pass
        elif u.path == '/printer/gcode/script' and 'DETECT_BED' in q.get('script', '') and FAIL != 'dirty': z = 174.5 if FAIL == 'high' else 69.3; S['toolhead'].update(position=[5, 5, z + 10, 0], homed_axes='xy'); S['probe']['last_z_result'] = z
        elif u.path == '/printer/gcode/script' and 'DETECT_BED' in q.get('script', ''): return self.say(400, {'error': {'message': '{"coded": "0002-0532-0000-0001", "msg": "detected dirty bed", "action": "pause"}'}})
        self.say(200, {'result': 'ok'})
print('fake U1 ready', flush=True)
ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 7125), H).serve_forever()
