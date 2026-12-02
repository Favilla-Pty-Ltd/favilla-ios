#!/usr/bin/env python3
"""Reference values for the Swift tests, made with embit (the library the KEY's
own multisig tests are checked against). Prints JSON.
The mnemonics are the public BIP-39 test vectors: never fund these wallets."""
import json, hashlib
from embit import bip39, bip32, script, ec
from embit.descriptor import Descriptor
from embit.networks import NETWORKS
from embit.psbt import PSBT
from embit.transaction import Transaction, TransactionInput, TransactionOutput

MN = ["abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
      "legal winner thank year wave sausage worth useful legal winner thank yellow",
      "letter advice cage absurd amount doctor acoustic avoid letter advice cage above"]
roots = [bip32.HDKey.from_seed(bip39.mnemonic_to_seed(m)) for m in MN]
out = {}
r = roots[0]
fp = r.my_fingerprint.hex()
acct = r.derive("m/84h/0h/0h").to_public()
out["fp"] = fp
out["xpub84"] = acct.to_base58()
out["zpub84"] = acct.to_base58(version=NETWORKS["main"]["zpub"])
single = Descriptor.from_string(f"wpkh([{fp}/84h/0h/0h]{acct.to_base58()}/<0;1>/*)")
from embit.descriptor.checksum import add_checksum
out["single"] = add_checksum(single.to_string())
out["single_addr"] = [single.derive(i, branch_index=0).address() for i in range(3)]
out["single_change"] = [single.derive(i, branch_index=1).address() for i in range(2)]
keys = []
for k in roots:
    a = k.derive("m/48h/0h/0h/2h").to_public()
    keys.append(f"[{k.my_fingerprint.hex()}/48h/0h/0h/2h]{a.to_base58()}/<0;1>/*")
multi = Descriptor.from_string("wsh(sortedmulti(2," + ",".join(keys) + "))")
out["multi"] = add_checksum(multi.to_string())
out["multi_addr"] = [multi.derive(i, branch_index=0).address() for i in range(2)]
out["multi_change"] = [multi.derive(0, branch_index=1).address()]
out["multi_ws0"] = multi.derive(0, branch_index=0).witness_script().data.hex()
out["Zpub48"] = roots[0].derive("m/48h/0h/0h/2h").to_public().to_base58(version=NETWORKS["main"]["Zpub"])
out["hash160_abc"] = hashlib.new("ripemd160", hashlib.sha256(b"abc").digest()).hexdigest()
out["ripemd_abc"] = hashlib.new("ripemd160", b"abc").hexdigest()
out["ripemd_long"] = hashlib.new("ripemd160", b"a" * 150).hexdigest()
# A previous transaction paying each wallet, to spend from.
def fund(desc, idx, value):
    t = Transaction(version=2, vin=[TransactionInput(bytes([7] * 32), 1)], vout=[TransactionOutput(1000, script.Script(bytes.fromhex("0014" + "11" * 20))), TransactionOutput(value, desc.derive(idx, branch_index=0).script_pubkey())])
    return t
f1 = fund(single, 0, 150000); f2 = fund(single, 2, 90000); f3 = fund(multi, 1, 500000)
out["fund"] = [f1.serialize().hex(), f2.serialize().hex(), f3.serialize().hex()]
out["fund_txid"] = [f1.txid().hex(), f2.txid().hex(), f3.txid().hex()]
if __name__ == "__main__":
    print(json.dumps(out, indent=1))
