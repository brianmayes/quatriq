#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""snapmaker-profiles.py: gives Quatriq the U1 profiles from Snapmaker's own Orca, the ones the U1 is tuned with. OrcaSlicer ships
   its own U1 profiles, and they clean the nozzle, level the bed and heat the plate differently.
   tools/snapmaker-profiles.py [Snapmaker Orca's profiles] [OrcaCore/resources] [App/Quatriq/Resources/Orca]
   Every preset is written out whole, with nothing left to inherit, in the shape OrcaSlicer 2.5's engine reads."""
import glob, json, os, re, shutil, sys
A = sys.argv[1:] + [None] * 3
SRC = A[0] or '/Applications/Snapmaker Orca.app/Contents/Resources/profiles'
CORE = A[1] or os.environ['QUATRIQ_BUILD'] + '/OrcaCore/resources'
DST = A[2] or 'App/Quatriq/Resources/Orca'
U1 = 'Snapmaker U1 (0.4 nozzle)'
HEADS, KINDS = 4, ['Direct Drive Standard', 'Direct Drive High Flow']
read = lambda f: json.load(open(f, encoding='utf-8-sig'))   # some of Snapmaker's files start with a byte order mark

def load(root):
    db = {}
    for v in ('OrcaFilamentLibrary', 'Snapmaker'):
        for kind in ('machine', 'process', 'filament'):
            for f in glob.glob(f'{root}/{v}/{kind}/**/*.json', recursive=True):
                d = read(f); db[(v, kind, d.get('name'))] = d
    return db
def flat(db, kind, name, v='Snapmaker'):
    if (v, kind, name) not in db: v = 'OrcaFilamentLibrary'
    d = db[(v, kind, name)]; r = flat(db, kind, d['inherits'], v) if d.get('inherits') else {}
    inc = d.get('include') or []
    for i in ([inc] if isinstance(inc, str) else inc):
        if (v, kind, i) in db: r.update(flat(db, kind, i, v))
    r.update(d); return r

snap, core = load(SRC), load(f'{CORE}/profiles')
DROP = ('inherits', 'include', 'renamed_from', 'version', 'is_custom_defined', 'compatible_printers_condition', 'compatible_prints', 'compatible_prints_condition', 'printer_flow_support', 'process_flow_support', 'filament_flow_support')
def clean(d, kind):
    r = {k: v for k, v in d.items() if k not in DROP}
    r.update({'type': kind, 'from': 'system', 'instantiation': 'true'}); return r

def machine():
    d, like = clean(flat(snap, 'machine', U1), 'machine'), flat(core, 'machine', U1)
    for k, v in d.items():
        w = like.get(k)
        if not isinstance(v, list) or not isinstance(w, list) or len(v) == len(w): continue
        if len(v) == HEADS and len(w) == HEADS * 2: d[k] = [x for x in v for _ in KINDS]      # one per toolhead: the same for both nozzle kinds
        elif len(v) == 2 and len(w) == HEADS * 4: d[k] = v * (HEADS * 2)                      # normal and silent mode
        else: raise SystemExit(f'{k}: {v} does not fit {w}')
    if isinstance(like.get('nozzle_type'), list) and isinstance(d.get('nozzle_type'), str): d['nozzle_type'] = [d['nozzle_type']] * len(like['nozzle_type'])
    for k in ('printer_extruder_id', 'printer_extruder_variant', 'extruder_variant_list', 'default_nozzle_volume_type', 'printer_structure'): d[k] = like[k]
    d['tool_change_on_wipe_tower'] = '1'   # otherwise a head can pull back and swap right above the print, and leave threads on it
    # Snapmaker's app works chamber_cooling_mode out from the filament. The engine knows the softening point it goes by.
    g = d['machine_start_gcode']; n = g
    for a, b in (('{if chamber_cooling_mode==0}', '{if min_vitrification_temperature > 70}'), ('{elsif chamber_cooling_mode==2}', '{elsif min_vitrification_temperature <= 50}')):
        assert a in n, a; n = n.replace(a, b)
    n = '\n'.join(l.rstrip() for l in n.replace('\\n', '\n').split('\n')); assert 'chamber_cooling_mode' not in n
    d['machine_start_gcode'] = n
    return d

# What Snapmaker's app assumes when a profile doesn't say, where OrcaSlicer 2.5 assumes something else.
ASSUMED = {'internal_solid_infill_pattern': 'monotonicline', 'max_bridge_length': '0', 'raft_first_layer_expansion': '-1', 'wall_direction': 'auto'}
def process(name):
    d = {**ASSUMED, **clean(flat(snap, 'process', name), 'process')}
    for k, v in d.items():
        if isinstance(v, list) and len(v) == 2 and k != 'compatible_printers': d[k] = v * HEADS   # standard nozzle, high-flow nozzle
    d.update(print_extruder_id=[str(h + 1) for h in range(HEADS) for _ in KINDS], print_extruder_variant=KINDS * HEADS, compatible_printers=[U1])
    return d

def filament(name, n):
    raw = flat(snap, 'filament', name); d = clean(raw, 'filament')
    flow = raw.get('filament_flow_support') or ['standard']
    assert flow[0] == 'standard', (name, flow)
    # The U1's own nozzle is the standard one, so that's the column that counts.
    for k, v in d.items():
        if isinstance(v, list) and len(v) > 1 and k != 'compatible_printers': d[k] = v[:1]
    d['filament_id'] = f'QTQ{n:03d}'; d['filament_extruder_variant'] = KINDS[:1]; d['compatible_printers'] = [U1]
    return d

def wanted(kind): return sorted(n for (v, k, n), d in snap.items() if v == 'Snapmaker' and k == kind and d.get('instantiation') == 'true' and U1 in flat(snap, kind, n).get('compatible_printers', []))
out = [('machine', U1, machine())] + [('process', n, process(n)) for n in wanted('process')] + [('filament', n, filament(n, i + 1)) for i, n in enumerate(wanted('filament'))]
tmp = DST + '.new'; shutil.rmtree(tmp, ignore_errors=True)
def put(path, d): os.makedirs(os.path.dirname(f'{tmp}/{path}'), exist_ok=True); json.dump(d, open(f'{tmp}/{path}', 'w'), indent=1, ensure_ascii=False)
model = read(f'{CORE}/profiles/Snapmaker/machine/Snapmaker U1.json'); model.update(nozzle_diameter='0.4', default_materials='Generic PLA @U1 0.4 nozzle')
put('profiles/Snapmaker/machine/Snapmaker U1.json', model)
idx = {'name': 'Snapmaker', 'version': read(f'{SRC}/Snapmaker.json')['version'], 'force_update': '0', 'description': 'Snapmaker Orca\'s U1 profiles',
       'machine_model_list': [{'name': 'Snapmaker U1', 'sub_path': 'machine/Snapmaker U1.json'}], 'process_list': [], 'filament_list': [], 'machine_list': []}
for kind, n, d in out:
    put(f'profiles/Snapmaker/{kind}/{n}.json', d); idx[f'{kind}_list'].append({'name': n, 'sub_path': f'{kind}/{n}.json'})
put('profiles/Snapmaker.json', idx)
put('profiles/OrcaFilamentLibrary.json', {'name': 'OrcaFilamentLibrary', 'version': '02.04.00.32', 'force_update': '0', 'description': 'Empty: the U1 profiles stand on their own', 'filament_list': []})
for f in ('info', 'flush'): shutil.copytree(f'{CORE}/{f}', f'{tmp}/{f}')
if os.path.exists(f'{DST}/settings.json'): shutil.copy(f'{DST}/settings.json', f'{tmp}/settings.json')
if os.path.isdir(DST):   # nothing is deleted: the last set moves aside
    old = f'_retired/Orca-{os.getpid()}'; os.makedirs('_retired', exist_ok=True); os.rename(DST, old)
os.rename(tmp, DST)
print(idx['version'], len(out), 'profiles,', sum(os.path.getsize(os.path.join(a, x)) for a, _, b in os.walk(DST) for x in b) // 1024, 'KB')
