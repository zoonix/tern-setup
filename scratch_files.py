"""Return only the Files pin and focus for the local pane's window."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys


# The plugin SDK exposes files_pin only as a toggle. Never send window contents to Lua.
socket = os.getenv('TERN_DAEMON_SOCKET') or Path(os.environ['TERN_PLUGIN_DATA']).parents[1] / 'daemon.sock'
tern = shutil.which('tern') or '/Applications/Tern.app/Contents/MacOS/tern'
result = subprocess.run([tern, 'ctl', 'state'], capture_output=True, timeout=3,
                        env={**os.environ, 'TERN_PANE': sys.argv[1], 'TERN_PANE_SOCKET': str(socket)})
if result.returncode:
    sys.exit(1)
state = json.loads(result.stdout)
files = state.get('files') or {}
if state.get('ok') and files.get('root'):
    print(json.dumps({'pane': state['focused']['id'], 'root': files['root'],
                      'shown': files['shown'], 'pinned': files['pinned']}))
