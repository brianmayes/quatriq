#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
# compare.sh: slices two small two-color models with Snapmaker Orca and puts its numbers beside Quatriq's: a flat tag at every layer
#   height, and a mushroom with and without supports. (Snapmaker's command line crashes on the toucan.)
#   tools/compare.sh folder     the first run writes the models and jobs.json for the app's `-batch`; the second compares
cd "$(dirname "$0")/.."; H="$1"; mkdir -p "$H"
PLA='Generic PLA @U1 0.4 nozzle'
if [ ! -f "$H/jobs.json" ]; then python3 - "$H" <<'PY'
import json, math, sys, zipfile
h = sys.argv[1]; N = 96
def disc(r, z0, z1):
    v = [(r * math.cos(2 * math.pi * i / N), r * math.sin(2 * math.pi * i / N), z) for z in (z0, z1) for i in range(N)] + [(0, 0, z0), (0, 0, z1)]
    t = []
    for i in range(N):
        j = (i + 1) % N; t += [(i, j, N + j), (i, N + j, N + i), (2 * N, j, i), (2 * N + 1, N + i, N + j)]
    return v, t
def save(name, parts):
    x = '<?xml version="1.0" encoding="UTF-8"?><model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources>'; c = ''
    for i, (v, t) in enumerate(parts, 1):
        x += f'<object id="{i}" type="model"><mesh><vertices>' + ''.join('<vertex x="%.5f" y="%.5f" z="%.5f"/>' % p for p in v) + '</vertices><triangles>' + ''.join('<triangle v1="%d" v2="%d" v3="%d"/>' % p for p in t) + '</triangles></mesh></object>'
        c += f'<part id="{i}" subtype="normal_part"><metadata key="name" value="Part {i}"/><metadata key="extruder" value="{i}"/></part>'
    n = len(parts) + 1
    x += f'<object id="{n}" type="model"><components>' + ''.join(f'<component objectid="{i}"/>' for i in range(1, n)) + f'</components></object></resources><build><item objectid="{n}" transform="1 0 0 0 1 0 0 0 1 135 135 0"/></build></model>'
    z = zipfile.ZipFile(f'{h}/{name}.3mf', 'w', zipfile.ZIP_DEFLATED)
    z.writestr('[Content_Types].xml', '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>')
    z.writestr('_rels/.rels', '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>')
    z.writestr('3D/3dmodel.model', x)
    z.writestr('Metadata/model_settings.config', f'<?xml version="1.0" encoding="UTF-8"?><config><object id="{n}"><metadata key="name" value="{name}"/><metadata key="extruder" value="1"/>{c}</object></config>')
    z.writestr('Metadata/project_settings.config', json.dumps({'filament_colour': ['#000000', '#E72F1D'], 'filament_type': ['PLA', 'PLA']})); z.close()
save('disc', [disc(17, 0, 1.45), disc(17, 1.45, 4)]); save('mushroom', [disc(15, 0, 20), disc(25, 20, 26)])
m = ['PLA PolyTerra'] * 4
json.dump([{'file': f'{h}/disc.3mf', 'out': f'{h}/quatriq-{q:.2f}.gcode', 'materials': m, 'quality': q} for q in (.08, .12, .16, .2, .24, .28)] +
          [{'file': f'{h}/mushroom.3mf', 'out': f'{h}/quatriq-{n}.gcode', 'materials': m, 'quality': .2, 'supports': n == 'supports'} for n in ('mushroom', 'supports')], open(f'{h}/jobs.json', 'w'))
PY
echo "wrote $H/jobs.json"; exit; fi
row() { grep -aE '^; (filament used \[g\]|total filament change|estimated printing time \(normal|total layers count)' "$1" | sed 's/.*[=:] *//' | tr '\n' '|'; }
one() { local n=$1 m=$2 q=$3; shift 3
  FILAMENT="$PLA" PROCESS="${q}mm Standard @Snapmaker U1 (0.4 nozzle)" python3 tools/golden.py "$H/$m.3mf" "$H/snapmaker-$n.gcode" "$@" > "$H/snapmaker-$n.txt" 2>&1 || { echo "$n: Snapmaker Orca failed: $(tail -1 "$H/snapmaker-$n.txt")"; return; }
  echo "$n"; echo "   snapmaker $(row "$H/snapmaker-$n.gcode")"; echo "   quatriq   $(row "$H/quatriq-$n.gcode")"; }
for q in 0.08 0.12 0.16 0.20 0.24 0.28; do one $q disc $q; done; one mushroom mushroom 0.20; one supports mushroom 0.20 enable_support=1
echo COMPARE-END
