#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""orca-settings.py Tab.cpp out.json: copies the layout of Orca's print and filament settings, its pages, groups and
order, for the Advanced screens. Names, limits and explanations come from the engine itself when the app asks."""
import json, re, sys
src = open(sys.argv[1], encoding='utf8').read()
src = '\n'.join(re.sub(r'(?<!:)//.*$', '', l) for l in src.split('\n'))
def body(name):
    i = src.index(f'void {name}()\n'); j = src.index('\n}', i); return src[i:j]
TOKEN = re.compile(r'add_options_page\(L\("([^"]+)"\)|new_optgroup\(L\("([^"]+)"\)|(?:append_single_option_line|get_option|create_single_option_line)\("([a-z0-9_A-Z]+)"|^\s*(?:for \(const std::string (?:&)?opt_key : \{\s*)?"([a-z0-9_]+)"\s*,?\s*$|for \(const std::string (?:&)?opt_key : \{\s*"([a-z0-9_]+)"|append_\w+_option\(\w*,?\s*"([a-z0-9_]+)"|append_\w+_option\("([a-z0-9_]+)"', re.M)
# Left out: what a phone can't do (scripts, plugins), what the app always sets itself, and bed plates the U1 doesn't have.
SKIP = re.compile(r'^(post_process|filename_format|.*plugin.*|gcode_label_objects|exclude_object|compatible_.*|default_filament_colour|filament_type|filament_vendor|'
                  r'(supertack|cool|eng|textured_cool)_plate_temp.*|pellet_flow_coefficient|enable_mixed_color_sublayer|.*_when_cut)$')
def pages(text):
    out, seen = [], set()
    for m in TOKEN.finditer(text):
        page, group, *keys = m.groups(); key = next((k for k in keys if k), None)
        if page: out.append({'name': page, 'groups': []})
        elif group: out[-1]['groups'].append({'name': group, 'keys': []})
        elif key and out and key not in seen and not SKIP.match(key):
            if not out[-1]['groups']: out[-1]['groups'].append({'name': '', 'keys': []})
            seen.add(key); out[-1]['groups'][-1]['keys'].append(key)
    for p in out: p['groups'] = [g for g in p['groups'] if g['keys']]
    return [p for p in out if p['groups']]
res = {'print': pages(body('TabPrint::build')), 'filament': pages(body('TabFilament::build')) + pages(body('TabFilament::add_filament_overrides_page'))}
json.dump(res, open(sys.argv[2], 'w'), indent=1)
for k, v in res.items():
    print(k, sum(len(g['keys']) for p in v for g in p['groups']), 'settings:', ', '.join(f"{p['name']} {sum(len(g['keys']) for g in p['groups'])}" for p in v))
