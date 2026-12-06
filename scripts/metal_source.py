#!/usr/bin/env python3
"""Write the vault search's Metal kernel, as the app compiles it, to a file (for scripts/metal_check.sh).

The kernel is a Swift string in App/Bitcoin/VaultSearch.swift (`static let source = \"\"\" ... \"\"\"`).
Also refuses a name in it that Metal keeps for itself, which needs no Apple compiler to check.
"""
import os, re, sys

here = os.path.dirname(os.path.abspath(__file__))
text = open(os.path.join(here, '..', 'App', 'Bitcoin', 'VaultSearch.swift')).read()
m = re.search(r'static let source = """\n(.*?)\n    """', text, re.S)
if not m:
    sys.exit('the kernel source was not found in VaultSearch.swift')
source = '\n'.join(l[4:] if l.startswith('    ') else l for l in m.group(1).split('\n')) + '\n'

# Names Metal keeps: its scalar and vector types, and the words of its address spaces and stages.
kept = {'half', 'float', 'double', 'int', 'uint', 'short', 'ushort', 'char', 'uchar', 'long', 'ulong', 'bool',
        'kernel', 'constant', 'device', 'thread', 'fragment', 'vertex', 'sampler', 'access', 'sample', 'read', 'write'}
for base in ('half', 'float', 'int', 'uint', 'short', 'ushort', 'char', 'uchar', 'bool'):
    kept |= {base + n for n in ('2', '3', '4')}
declared = set(re.findall(r'\b(?:uint|int|State|Block)\s+([A-Za-z_]\w*)\s*[=;,\[\)]', source))
clash = sorted(declared & kept)
if clash:
    sys.exit('the kernel uses a name Metal keeps for itself: ' + ', '.join(clash))

if len(sys.argv) > 1:
    open(sys.argv[1], 'w').write(source)
print('kernel: %d lines, %d names declared, none of them Metal\'s own' % (source.count('\n'), len(declared)))
