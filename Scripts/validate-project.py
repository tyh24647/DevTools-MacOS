"""Validate the standalone Catalyst project's selected target and file references."""
from pathlib import Path
import plistlib
import subprocess

root = Path(__file__).resolve().parent.parent
project = root / 'DevTools-MacOS.xcodeproj'
data = plistlib.loads(subprocess.check_output(['plutil', '-convert', 'xml1', '-o', '-', str(project / 'project.pbxproj')]))
objects = data['objects']
targets = objects[data['rootObject']]['targets']
assert len(targets) == 1
app = objects[targets[0]]
assert app['name'] == 'DevTools-MacOS'
assert not app.get('dependencies')
for key in objects[app['buildConfigurationList']]['buildConfigurations']:
    settings = objects[key]['buildSettings']
    assert settings['SUPPORTS_MACCATALYST'] == 'YES'
    assert settings['DEPLOYMENT_LOCATION'] == 'NO'
for key in app['buildPhases']:
    phase = objects[key]
    assert phase['isa'] != 'PBXCopyFilesBuildPhase', 'iOS extensions must not be embedded'
    for build_key in phase.get('files', []):
        ref = objects[build_key].get('fileRef')
        if ref:
            file = objects[ref]
            if file.get('sourceTree') == 'SOURCE_ROOT':
                assert (root / file['path']).exists(), file['path']
print('Validated standalone Mac Catalyst target, build configurations and source references.')
