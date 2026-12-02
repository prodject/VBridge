"""Exercise installer transactions in a temporary filesystem with mocked Linux services."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
INSTALLER = REPO / 'TurnBridge/DeployAssets/csqtt-deploy.sh'
SHA = 'e6f5b785feda10991060f6ac024a8faf5e740b168a991ab2a0e065505b215e8c'

class DeployTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in ('opt','etc/systemd/system','etc/sysctl.d','var/backups','var/log','tmp','bin'):
            (self.root/name).mkdir(parents=True, exist_ok=True)
        source = INSTALLER.read_text()
        # Only the test's copy is rewritten. Production paths have no test hook.
        for prefix in ('/opt/vbridge-csqtt','/etc/systemd/system','/etc/sysctl.d','/var/backups','/var/log','/tmp/csqtt','/tmp/vbridge-csqtt-config.json'):
            source = source.replace(prefix, str(self.root)+prefix)
        self.script = self.root/'deploy.sh'
        self.script.write_text(source)
        self.env = dict(os.environ, PATH=str(self.root/'bin')+':'+os.environ['PATH'], TEST_ROOT=str(self.root), CSQTT_BINARY_SHA256=SHA)
        self.executable('id', '#!/bin/sh\necho 0\n')
        for command in ('apt-get','sysctl','journalctl','sleep','curl'):
            self.executable(command, '#!/bin/sh\nexit 0\n')
        self.executable('ss', '#!/bin/sh\necho listener\n')
        self.executable('sha256sum', '#!/bin/sh\ncat >/dev/null\n[ "${FAIL_SHA:-0}" = 0 ]\n')
        self.executable('systemctl', '''#!/bin/bash
printf '%s\n' "$*" >> "$TEST_ROOT/systemctl.log"
case "$1" in
stop) echo stopped > "$TEST_ROOT/state";;
start) echo active > "$TEST_ROOT/state";;
restart) if [ "${FAIL_RESTART:-0}" = 1 ]; then echo failed > "$TEST_ROOT/state"; else echo active > "$TEST_ROOT/state"; fi;;
is-active) [ "$(cat "$TEST_ROOT/state" 2>/dev/null)" = active ];;
esac
''')
        self.executable('iptables', '''#!/usr/bin/env python3
import json,os,sys,pathlib
p=pathlib.Path(os.environ['TEST_ROOT'])/'rules.json'
r=json.loads(p.read_text()) if p.exists() else []
a=sys.argv[1:];i=next(i for i,v in enumerate(a) if v in ('-C','-I','-D'))
op=a[i];a[i]='RULE';key=repr(a)
if op=='-C':sys.exit(0 if key in r else 1)
if op=='-I':r.append(key)
if op=='-D':r.remove(key)
p.write_text(json.dumps(r))
''')

    def executable(self, name, source):
        path = self.root/'bin'/name
        path.write_text(source)
        path.chmod(0o755)

    @property
    def work(self):
        return self.root/'opt/vbridge-csqtt'

    def upload(self, peer=46000):
        (self.root/'tmp/csqtt').write_text('#!/bin/sh\necho "csqtt 2.5.0"\n')
        config = dict(main_password='main-secret',web_user='admin',web_password='web-secret',dns='1.1.1.1,8.8.8.8',peer_port=peer,web_port=46002,ssh_port=22)
        (self.root/'tmp/vbridge-csqtt-config.json').write_text(json.dumps(config))

    def run_deploy(self, action='install', **env):
        return subprocess.run(['bash', str(self.script), action], env=dict(self.env, **env), text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=15)

    def install(self):
        self.upload()
        result = self.run_deploy()
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_install_network_idempotence_and_uninstall(self):
        self.install()
        self.assertEqual((self.work/'version').read_text().strip(), '2.5.0')
        self.assertEqual((self.work/'config/csqtt.env').stat().st_mode & 0o777, 0o600)
        self.assertNotIn('main-secret', (self.work/'config/csqtt.env').read_text())
        self.assertIn('main-secret', (self.work/'config/deploy-overrides.json').read_text())
        helper = self.work/'network.sh'
        subprocess.run(['bash','-n',str(helper)],check=True)
        for _ in range(2):
            subprocess.run(['bash',str(helper),'up'],env=self.env,check=True)
            self.assertEqual(len(json.loads((self.root/'rules.json').read_text())),7)
        result=self.run_deploy('uninstall')
        self.assertEqual(result.returncode,0,result.stdout)
        self.assertFalse(self.work.exists())
        self.assertEqual(json.loads((self.root/'rules.json').read_text()),[])

    def test_bad_checksum_does_not_stop_existing_service(self):
        self.install()
        before=(self.root/'systemctl.log').read_text()
        self.upload()
        result=self.run_deploy(CSQTT_PRESERVE_CONFIG='1',FAIL_SHA='1')
        self.assertNotEqual(result.returncode,0)
        self.assertEqual((self.root/'systemctl.log').read_text(),before)
        self.assertTrue(self.work.exists())

    def test_update_preserves_database_and_settings(self):
        self.install()
        (self.work/'config/csqtt.db').write_bytes(b'database-sentinel')
        before=(self.work/'config/deploy.json').read_bytes()
        self.upload(peer=46100)
        result=self.run_deploy(CSQTT_PRESERVE_CONFIG='1')
        self.assertEqual(result.returncode,0,result.stdout)
        self.assertEqual((self.work/'config/deploy.json').read_bytes(),before)
        self.assertEqual((self.work/'config/csqtt.db').read_bytes(),b'database-sentinel')
        self.assertTrue(list((self.root/'var/backups').glob('vbridge-csqtt.*/server/config/csqtt.db')))

    def test_failed_update_rolls_back(self):
        self.install()
        old_binary=(self.work/'csqtt').read_bytes()
        (self.work/'config/csqtt.db').write_bytes(b'old-db')
        self.upload()
        with (self.root/'tmp/csqtt').open('a') as f:
            f.write('# candidate runtime\n')
        result=self.run_deploy(CSQTT_PRESERVE_CONFIG='1',FAIL_RESTART='1')
        self.assertNotEqual(result.returncode,0,result.stdout)
        self.assertIn('restored',result.stdout)
        self.assertEqual((self.work/'csqtt').read_bytes(),old_binary)
        self.assertEqual((self.work/'config/csqtt.db').read_bytes(),b'old-db')
        self.assertEqual((self.root/'state').read_text().strip(),'active')

    def test_failed_fresh_install_removes_partial_install(self):
        self.upload()
        result=self.run_deploy(FAIL_RESTART='1')
        self.assertNotEqual(result.returncode,0,result.stdout)
        self.assertFalse(self.work.exists())
        self.assertFalse((self.root/'etc/systemd/system/vbridge-csqtt.service').exists())

    def test_rejects_port_collision_before_cutover(self):
        self.upload(peer=22)
        result=self.run_deploy()
        self.assertNotEqual(result.returncode,0)
        self.assertFalse(self.work.exists())

if __name__ == '__main__':
    unittest.main()
