#!/usr/bin/env python3
"""Extract pinned CSQTT 2.5.0 server assets, verifying upstream provenance."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import struct
import urllib.request
import zipfile

URL = 'https://github.com/amurcanov/csqtt/releases/download/v2.5.0/CSQTT-universal.apk'
PINS = {
    'amd64': (10999960, 62, 'e6f5b785feda10991060f6ac024a8faf5e740b168a991ab2a0e065505b215e8c'),
    'arm64': (9304696, 183, 'd8930e19d628dec7715def67c6cc7a9a2d66120bbb7559b2db403763fa6fc73e'),
}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--apk', type=Path, help='Use an already downloaded release APK')
    args = parser.parse_args()
    if args.apk:
        data = args.apk.read_bytes()
    else:
        with urllib.request.urlopen(URL, timeout=120) as response:
            data = response.read()
    assets = Path(__file__).resolve().parents[1] / 'TurnBridge/DeployAssets'
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        provenance = archive.read('assets/csqtt.server-provenance.json')
        manifest = json.loads(provenance)
        if manifest['version'] != '2.5.0':
            raise ValueError('Unexpected server version')
        outputs = {}
        for arch, (size, machine, sha) in PINS.items():
            name = 'csqtt-linux-' + arch
            binary = archive.read('assets/' + name)
            if len(binary) != size or hashlib.sha256(binary).hexdigest() != sha:
                raise ValueError('Server checksum mismatch: ' + arch)
            if binary[:6] != b'\x7fELF\x02\x01' or struct.unpack('<H', binary[18:20])[0] != machine:
                raise ValueError('Server ELF architecture mismatch: ' + arch)
            artifact = next(a for a in manifest['artifacts'] if a['assetName'] == name)
            if artifact['binarySha256'].lower() != sha or artifact['binarySize'] != size or artifact['elfMachine'] != machine:
                raise ValueError('Server provenance mismatch: ' + arch)
            outputs[name] = binary
        outputs['csqtt-server-provenance.json'] = (json.dumps(manifest, indent=2)+'\n').encode()
        outputs['csqtt-LICENSE'] = archive.read('assets/licenses/CSQTT-LICENSE')
        # Do not replace any assets before every checksum is verified.
        for name, output in outputs.items():
            path = assets / name
            temp = path.with_suffix(path.suffix + '.download')
            temp.write_bytes(output)
            temp.chmod(0o644)
            temp.replace(path)
    print('Verified CSQTT 2.5.0 assets: amd64, arm64')

if __name__ == '__main__':
    main()
