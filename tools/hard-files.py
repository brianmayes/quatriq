#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""hard-files.py folder: makes awkward models (painted, huge, open, inside out, plate-filling) and a job list for `-batch`."""
import json, math, os, struct, sys, zipfile
D = sys.argv[1]; TOUCAN = os.path.abspath(sys.argv[2]); EXTRA = sys.argv[3:]
os.makedirs(D + '/out', exist_ok=True)
def sphere(r, n, cx=0, cy=0):
    v = [(cx, cy, 0)]; f = []; m = n * 2
    for i in range(1, n):
        a = math.pi * i / n
        for j in range(m): b = 2 * math.pi * j / m; v.append((cx + r * math.sin(a) * math.cos(b), cy + r * math.sin(a) * math.sin(b), r - r * math.cos(a)))
    v.append((cx, cy, 2 * r)); top = len(v) - 1; at = lambda i, j: 1 + (i - 1) * m + j % m
    for j in range(m):
        f.append((0, at(1, j + 1), at(1, j))); f.append((top, at(n - 1, j), at(n - 1, j + 1)))
        for i in range(1, n - 1): f += [(at(i, j), at(i, j + 1), at(i + 1, j)), (at(i, j + 1), at(i + 1, j + 1), at(i + 1, j))]
    return v, f
def box(x, y, z, ox=0, oy=0, oz=0):
    v = [(ox + x * (i & 1), oy + y * (i >> 1 & 1), oz + z * (i >> 2 & 1)) for i in range(8)]
    return v, [(0, 2, 1), (1, 2, 3), (4, 5, 6), (5, 7, 6), (0, 1, 4), (1, 5, 4), (2, 6, 3), (3, 6, 7), (0, 4, 2), (2, 4, 6), (1, 3, 5), (3, 7, 5)]
def stl(n, v, f):
    with open(f'{D}/{n}.stl', 'wb') as o:
        o.write(b' ' * 80 + struct.pack('<I', len(f)))
        for t in f: o.write(struct.pack('<12fH', 0, 0, 0, *v[t[0]], *v[t[1]], *v[t[2]], 0))
def mf(n, parts, colors=('#000000', '#FFFFFF', '#E72F1D', '#003776'), kinds=('PLA',) * 4):
    x = ['<?xml version="1.0"?><model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources>']; c = []
    for i, (v, f, e, paint) in enumerate(parts, 1):
        x.append(f'<object id="{i}" type="model"><mesh><vertices>' + ''.join('<vertex x="%.5f" y="%.5f" z="%.5f"/>' % p for p in v) + '</vertices><triangles>')
        x.append(''.join(f'<triangle v1="{a}" v2="{b}" v3="{d}"' + (f' paint_color="{paint[k]}"' if paint and paint[k] else '') + '/>' for k, (a, b, d) in enumerate(f)) + '</triangles></mesh></object>')
        c.append(f'<part id="{i}" subtype="normal_part"><metadata key="name" value="Part {i}"/><metadata key="extruder" value="{e}"/></part>')
    N = len(parts) + 1
    x.append(f'<object id="{N}" type="model"><components>' + ''.join(f'<component objectid="{i}"/>' for i in range(1, N)) + f'</components></object></resources><build><item objectid="{N}" transform="1 0 0 0 1 0 0 0 1 135 135 0"/></build></model>')
    z = zipfile.ZipFile(f'{D}/{n}.3mf', 'w', zipfile.ZIP_DEFLATED)
    z.writestr('[Content_Types].xml', '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>')
    z.writestr('_rels/.rels', '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="r" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>')
    z.writestr('3D/3dmodel.model', ''.join(x))
    z.writestr('Metadata/model_settings.config', f'<?xml version="1.0"?><config><object id="{N}"><metadata key="name" value="{n}"/><metadata key="extruder" value="1"/>{"".join(c)}</object></config>')
    z.writestr('Metadata/project_settings.config', json.dumps({'filament_colour': list(colors), 'filament_type': list(kinds)})); z.close()

v, f = sphere(20, 60)
def code(t):
    x = sum(v[i][0] for i in t) / 3; z = sum(v[i][2] for i in t) / 3
    # "8" white, "0C" red, "1C" blue, "" as the part; along the seams, triangles split four ways into several colors.
    if abs(x) < 1: return '0C8443'
    if abs(z - 20) < 1: return '1C1C883'
    return ('8' if z < 20 else '0C') if x < 0 else ('' if z < 20 else '1C')
mf('painted', [(v, f, 1, [code(t) for t in f])])
stl('huge-mesh', *sphere(60, 600, 135, 135)); stl('full-width', *box(269.8, 269.8, 4))
stl('plate-filling', *box(268, 268, 40)); stl('too-big', *box(300, 100, 20)); stl('tall', *box(12, 12, 269, 129, 129)); stl('tiny', *box(2, 2, 2))
b = box(30, 30, 20); stl('open', b[0], b[1][:-3]); stl('inside-out', b[0], [(a, c, d) for a, d, c in b[1]])
mf('no-room', [(*box(262, 262, 5, -131, -131), 1, None), (*box(262, 262, 5, -131, -131, 5), 2, None)])
mf('corner', [(*box(200, 200, 5, -132, -68), 1, None), (*box(200, 200, 5, -132, -68, 5), 2, None)])
mf('three-kinds', [(*box(30, 30, 5, -15, -15), 1, None), (*box(30, 30, 5, -15, -15, 5), 2, None), (*box(30, 30, 5, -15, -15, 10), 3, None)], kinds=('PLA', 'PETG', 'TPU', 'PLA'))
jobs = []
def job(tag, file, **k): jobs.append({'file': file if file.startswith('/') else f'{D}/{file}', 'out': f'{D}/out/{tag}.gcode', **k})
for q in (0.08, 0.12, 0.16, 0.2, 0.24, 0.28): job(f'toucan-{q}', TOUCAN, quality=q)
job('toucan-no-tower', TOUCAN, tower=False); job('toucan-strong', TOUCAN, walls=6, infill=100); job('toucan-hollow', TOUCAN, walls=1, infill=0); job('toucan-stop', TOUCAN, stop=2.0)
job('toucan-big', TOUCAN, scale=1.9)
for n in ('painted.3mf', 'huge-mesh.stl', 'plate-filling.stl', 'full-width.stl', 'too-big.stl', 'tall.stl', 'tiny.stl', 'open.stl', 'inside-out.stl', 'no-room.3mf', 'corner.3mf', 'three-kinds.3mf'): job(n.rsplit('.', 1)[0], n)
kinds = ['PLA', 'PLA PolyTerra', 'PLA PolyLite', 'PLA Silk', 'PLA-CF', 'PLA-S', 'PETG', 'PETG HF', 'PETG-CF', 'TPU', 'ABS', 'ASA', 'PA-CF', 'PET', 'PVA', 'PC']
for k in kinds: job('kind-' + k.replace(' ', '-'), 'inside-out.stl', materials=[k] * 4)
for k in ('ABS', 'ASA', 'PA-CF', 'PET', 'PLA', 'PETG', 'PVA'): job('smooth-' + k, 'inside-out.stl', materials=[k] * 4, smooth=True)
for i, e in enumerate(EXTRA): job(f'extra-{i}-' + os.path.basename(e).rsplit('.', 1)[0].replace(' ', '-'), e)
for e in EXTRA:
    if 'Hearth' in e: [job(f'plate-{p + 1}', e, plate=p) for p in range(6)]
json.dump(jobs, open(f'{D}/jobs.json', 'w'), indent=1); print(len(jobs), 'jobs')
