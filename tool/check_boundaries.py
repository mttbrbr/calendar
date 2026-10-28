#!/usr/bin/env python3
"""Fail on forbidden dependencies without requiring an analyzer plugin."""
from pathlib import Path
import re
import sys

allowed = {
    'calendar_domain': set(),
    'calendar_layout': set(),
    'calendar_time': {'calendar_domain', 'timezone', 'rrule', 'crypto'},
    'calendar_icalendar': {'calendar_domain', 'calendar_time'},
    'calendar_store': {'calendar_domain', 'drift', 'sqlite3'},
    'calendar_caldav': {'http', 'xml', 'crypto'},
    'calendar_sync': {'calendar_icalendar', 'calendar_time', 'calendar_domain', 'calendar_store', 'calendar_caldav', 'crypto'},
}
errors = []
for package, dependencies in allowed.items():
    for file in (Path('packages') / package / 'lib').rglob('*.dart'):
        if package in {'calendar_domain', 'calendar_layout'}:
            for imported in re.findall(r"(?:import|export)\s+['\"]dart:([^'\"]+)", file.read_text()):
                if imported in {'io', 'ffi', 'ui', 'html', 'js', 'js_interop'}:
                    errors.append(f'{file}: platform library dart:{imported} in a pure package')
        for imported in re.findall(r"(?:import|export)\s+['\"]package:([^'\"]+)", file.read_text()):
            dependency = imported.split('/')[0]
            if dependency != package and dependency not in dependencies:
                errors.append(f'{file}: forbidden dependency {dependency}')
            if dependency != package and '/src/' in imported:
                errors.append(f'{file}: private package API {imported}')
if errors:
    sys.exit('\n'.join(errors))
print('Architecture boundaries passed.')
