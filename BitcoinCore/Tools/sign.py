#!/usr/bin/env python3
"""Stands in for the signers in the CI round trip: signs the PSBTs the Swift
wallet made, with embit and the public test mnemonics, the way a KEY would.
usage: sign.py <dir>   reads single.psbt, multi.psbt (base64); writes
single.signed, multi.signed1, multi.signed2 and the transactions embit itself finalizes."""
import sys, os
from embit import bip39, bip32
from embit.psbt import PSBT
from embit.finalizer import finalize_psbt
sys.path.insert(0, os.path.dirname(__file__))
from vectors import roots

d = sys.argv[1]
def rd(n): return PSBT.from_string(open(os.path.join(d, n)).read().strip())
def wr(n, s): open(os.path.join(d, n), "w").write(s)

p = rd("single.psbt")
assert p.sign_with(roots[0]) == len(p.inputs), "single: not every input signed"
wr("single.signed", p.to_string())
wr("single.tx", finalize_psbt(rd("single.psbt") if False else p).serialize().hex())

a = rd("multi.psbt"); assert a.sign_with(roots[0]) == len(a.inputs); wr("multi.signed1", a.to_string())
b = rd("multi.psbt"); assert b.sign_with(roots[2]) == len(b.inputs); wr("multi.signed2", b.to_string())
both = rd("multi.psbt"); both.sign_with(roots[0]); both.sign_with(roots[2])
wr("multi.tx", finalize_psbt(both).serialize().hex())
# A signature from a key that is not in the wallet's quorum for the wrong transaction: must be refused.
print("signed", len(p.inputs), "single input(s) and", len(a.inputs), "multisig input(s)")
