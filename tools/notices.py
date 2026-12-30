#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
# notices.py: gathers the licenses of everything inside the engine into App/Quatriq/Resources/Notices.txt,
# from the sources OrcaCore was built from.
import os, sys
ROOT = os.environ['QUATRIQ_BUILD']
D = f'{ROOT}/core/device/deps/dep_%s-prefix/src/dep_%s/'
S = f'{ROOT}/OrcaCore/deps_src/'
def dep(n, f): return (D % (n, n)) + f
LIST = [('Boost', dep('Boost', 'LICENSE_1_0.txt')), ('oneTBB', dep('TBB', 'LICENSE.txt')), ('Eigen', dep('Eigen', 'COPYING.MPL2')),
  ('OpenVDB', dep('OpenVDB', 'LICENSE')), ('OpenEXR', dep('OpenEXR', 'LICENSE.md')), ('Blosc', dep('Blosc', 'LICENSE.txt')), ('Blosc', dep('Blosc', 'LICENSES/BLOSC.txt')),
  ('CGAL', dep('CGAL', 'LICENSE')), ('GMP and MPFR', dep('GMP', 'COPYING.LESSERv3')), ('NLopt', dep('NLopt', 'COPYING')), ('Qhull', dep('Qhull', 'COPYING.txt')),
  ('OpenCV', dep('OpenCV', 'LICENSE')), ('Open CASCADE', dep('OCCT', 'OCCT_LGPL_EXCEPTION.txt')), ('Open CASCADE', dep('OCCT', 'LICENSE_LGPL_21.txt')), ('Assimp', dep('Assimp', 'LICENSE')),
  ('Draco', dep('Draco', 'LICENSE')), ('cereal', dep('Cereal', 'LICENSE')), ('Expat', dep('EXPAT', 'COPYING')), ('Expat', dep('EXPAT', 'expat/COPYING')),
  ('libpng', dep('PNG', 'LICENSE')), ('libjpeg-turbo', dep('JPEG', 'LICENSE.md')),
  ('Anti-Grain Geometry', S + 'agg/copying'), ('libnest2d', S + 'libnest2d/LICENSE.txt'), ('MCUT', S + 'mcut/LICENSE.txt'), ('miniLZO', S + 'minilzo/COPYING'),
  ('earcut', S + 'earcut/LICENSE'), ('miniz', S + 'miniz/LICENSE')]
NOTE = 'libnoise, copyright Jason Bevins, under the GNU LGPL 2.1 or later. Its text is under Open CASCADE, above.'
out = ['''Quatriq's slicing engine is OrcaSlicer 2.5.4 (GNU AGPL 3.0), packaged as OrcaCore, with one small change of ours. OrcaSlicer is built on Bambu Studio, PrusaSlicer and Slic3r, and Quatriq wouldn't exist without the people who made all four.

The printer, print and filament profiles come from Snapmaker Orca 2.4.3 (GNU AGPL 3.0).

The engine also contains the libraries below. Quatriq's source page has the exact sources and build steps.''']
seen, missing = {}, []
for n, p in LIST:
    if not os.path.isfile(p): missing.append((n, p)); continue
    t = open(p, encoding='utf-8', errors='replace').read().replace('\r', '').strip('\n'); key = ' '.join(t.split())
    out.append('━━━━━━━━\n' + n)
    if key in seen: out.append(f'Same license as {seen[key]}, above.'); continue
    seen[key] = n
    out.append(t)
out.append('━━━━━━━━\n' + NOTE)
have = {n for n, p in LIST if os.path.isfile(p)}
open('App/Quatriq/Resources/Notices.txt', 'w').write('\n\n'.join(out) + '\n')
print(len(have), 'licenses,', len(open('App/Quatriq/Resources/Notices.txt').read()) // 1024, 'KB; none for', sorted({n for n, _ in missing} - have))
