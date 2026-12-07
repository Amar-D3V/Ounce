"""The Python side of the bridge, on the Mac: subprocess calls nxnative-style go through the library in-process.
Usage: python3 ounce/bridge/tests/test_python.py <libounce_bridge.dylib>"""
import os, plistlib, subprocess, sys, tempfile
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'python'))
os.environ['OUNCE_BRIDGE_LIB'] = sys.argv[1]
os.environ['OUNCE_BRIDGE'] = '1'
import ounce_bridge
ounce_bridge.install()
fails = 0
def check(name, cond):
    global fails
    print(('ok   ' if cond else 'FAIL ') + name)
    fails += not cond
d = tempfile.mkdtemp()
p = os.path.join(d, 'Info.plist')
with open(p, 'wb') as f: plistlib.dump({'CFBundleName': 'Ounce'}, f)
# nxnative's forms: plutil -replace in a check_call, plutil -convert json -o - captured as text, a cwd-relative path
subprocess.check_call(['plutil', '-replace', 'DMTitleID', '-string', '0100', '--', p])
check('check_call edits the file', plistlib.load(open(p, 'rb'))['DMTitleID'] == '0100')
r = subprocess.run(['plutil', '-convert', 'json', '-o', '-', 'Info.plist'], capture_output=True, text=True, cwd=d)
check('run(capture_output, text, cwd)', r.returncode == 0 and '"DMTitleID":"0100"' in r.stdout)
check('the bridge ran it (help text)', 'ounce-bridge' in subprocess.check_output(['plutil', '-help'], text=True))
r = subprocess.run(['plutil', '-remove', 'Nope', p], capture_output=True)
check('failure: exit code and stderr', r.returncode == 1 and b'No value to remove' in r.stderr)
try:
    subprocess.run(['plutil', '-remove', 'Nope', p], check=True, capture_output=True); check('check=True raises', False)
except subprocess.CalledProcessError as e:
    check('check=True raises CalledProcessError', e.returncode == 1)
r = subprocess.run(['plutil', '-convert', 'xml1', '-o', '-', '-'], input=open(p, 'rb').read(), capture_output=True)
check('stdin through input=', r.returncode == 0 and b'<key>DMTitleID</key>' in r.stdout)
r = subprocess.run(['plutil', '-help'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
check('stderr=STDOUT', 'ounce-bridge' in r.stdout)
check('tools the bridge lacks use the real Popen', subprocess.check_output(['echo', 'hi'], text=True) == 'hi\n')
os.environ['OUNCE_ON_IOS'] = '1'
import importlib; importlib.reload(ounce_bridge); ounce_bridge.install()
try:
    subprocess.run(['make', '-v'], capture_output=True); check('iOS: a missing tool raises FileNotFoundError', False)
except FileNotFoundError:
    check('iOS: a missing tool raises FileNotFoundError', True)
sys.exit(1 if fails else 0)
