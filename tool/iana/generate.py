#!/usr/bin/env python3
"""Generate pinned IANA data and independent Python/zoneinfo reference vectors.

No network or system timezone database is used. Build the official matching zic
from checksum-verified archives, preserve 64-bit transitions AND the POSIX tail.
"""
import argparse
import base64
import datetime as dt
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tarfile
import tempfile
import textwrap
from zoneinfo import ZoneInfo

VERSION = '2026e'
HASHES = {
    'data': 'b26882805f26aac59d5b222978e6580484b834ccdc98be89df2f05a6dc53a652',
    'code': 'cc3d27ca2a0d8399504551b920970d80af83bfb9c216e8082a15491921935d54',
}
SOURCES = ['africa', 'antarctica', 'asia', 'australasia', 'europe',
           'northamerica', 'southamerica', 'etcetera', 'backward']
UTC = dt.timezone.utc
MIN_TIME = int(dt.datetime(1, 1, 1, tzinfo=UTC).timestamp())
MAX_TIME = 253402300800  # 10000-01-01T00:00:00Z, outside iCalendar's year range.


def extract(path, target, expected):
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        raise ValueError(f'Checksum mismatch: {path.name}')
    with tarfile.open(path) as archive:
        for member in archive.getmembers():
            if not member.isfile():
                continue
            output = (target / member.name).resolve()
            if not output.is_relative_to(target):
                raise ValueError('Unsafe source archive member')
            output.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(member) as source, output.open('wb') as sink:
                shutil.copyfileobj(source, sink)


def offset(text):
    sign = -1 if text.startswith('-') else 1
    numbers = list(map(int, text.lstrip('+-').split(':')))
    if len(numbers) > 3 or any(n > 59 for n in numbers[1:]):
        raise ValueError('Invalid POSIX clock value')
    return sign * sum(n * factor for n, factor in zip(numbers, [3600, 60, 1]))


def future_rule(text):
    if not text:
        return None
    name = r'(?:[A-Za-z]{3,}|<[^<>]+>)'
    clock = r'[+-]?\d+(?::\d{1,2}){0,2}'
    match = re.fullmatch(f'({name})({clock})(?:({name})({clock})?(?:,([^,]+),([^,]+))?)?', text)
    if match is None:
        raise ValueError(f'Unsupported POSIX footer: {text}')
    standard = [match[1].strip('<>'), -offset(match[2])]
    if match[3] is None:
        return {'s': standard}
    if match[5] is None:
        raise ValueError('DST footer must specify its transition rules')
    daylight = [match[3].strip('<>'), -offset(match[4]) if match[4] else standard[1] + 3600]

    def rule(value):
        found = re.fullmatch(r'M(\d{1,2})\.(\d)\.(\d)(?:/(.+))?', value)
        if found is None:
            # Abort regeneration instead of misinterpreting a new tzdb grammar.
            raise ValueError(f'Unsupported POSIX transition: {value}')
        month, week, weekday = map(int, found.group(1, 2, 3))
        if not 1 <= month <= 12 or not 1 <= week <= 5 or not 0 <= weekday <= 6:
            raise ValueError('Invalid POSIX transition date')
        seconds = offset(found[4]) if found[4] else 7200
        if abs(seconds) > 167 * 3600 + 59 * 60 + 59:
            raise ValueError('POSIX transition time exceeds TZif v3 range')
        return [month, week, weekday, seconds]

    return {'s': standard, 'd': daylight, 'a': rule(match[5]), 'b': rule(match[6])}


def read_tzif(data):
    if data[:4] != b'TZif' or data[4:5] not in (b'2', b'3', b'4'):
        raise ValueError('Expected a modern TZif file')
    def header(position):
        return struct.unpack_from('>6l', data, position + 20)
    a, b, leaps, times, types, chars = header(0)
    second = 44 + a + b + leaps * 8 + times * 5 + types * 6 + chars
    a, b, leaps, times, types, chars = header(second)
    start = second + 44
    transitions = list(struct.unpack_from('>' + str(times) + 'q', data, start)) if times else []
    indices = list(data[start + times * 8:start + times * 9])
    type_start = start + times * 9
    abbreviations = data[type_start + types * 6:type_start + types * 6 + chars]
    zones = []
    for i in range(types):
        east, daylight, abbreviation = struct.unpack_from('>lBB', data, type_start + i * 6)
        name = abbreviations[abbreviation:].split(b'\0', 1)[0].decode('ascii')
        zones.append([east, daylight, name])
    end = type_start + types * 6 + chars + leaps * 12 + a + b
    footer = data[end:].decode('ascii').strip('\n')
    initial = 0
    kept = []
    kept_indices = []
    for timestamp, index in zip(transitions, indices):
        if timestamp < MIN_TIME:
            initial = index
        elif timestamp < MAX_TIME:
            kept.append(timestamp)
            kept_indices.append(index)
    return {'t': kept, 'i': kept_indices, 'z': zones, 'o': initial,
            'p': footer, 'f': future_rule(footer)}


def generate(data_archive, code_archive, destination, references):
    with tempfile.TemporaryDirectory(prefix='calendar-iana-') as temporary:
        root = Path(temporary).resolve()
        source = root / 'source'
        source.mkdir()
        extract(data_archive, source, HASHES['data'])
        extract(code_archive, source, HASHES['code'])
        subprocess.run(['make', 'zic'], cwd=source, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
        compiled = root / 'zoneinfo'
        subprocess.run([str(source / 'zic'), '-b', 'fat', '-d', str(compiled), *SOURCES],
                       cwd=source, check=True)
        names = {}
        records = []
        by_digest = {}
        vectors = []
        for file in sorted(compiled.rglob('*')):
            if not file.is_file():
                continue
            if not file.resolve().is_relative_to(compiled):
                raise ValueError('Timezone link escaped the build directory')
            name = file.relative_to(compiled).as_posix()
            raw = file.read_bytes()
            digest = hashlib.sha256(raw).hexdigest()
            if digest not in by_digest:
                by_digest[digest] = len(records)
                records.append(read_tzif(raw))
            names[name] = by_digest[digest]
            with file.open('rb') as stream:
                authority = ZoneInfo.from_file(stream, key=name)
            for year in [2026, 2038, 2040, 2099]:
                for month in [1, 7]:
                    instant = dt.datetime(year, month, 15, 12, tzinfo=UTC)
                    local = instant.astimezone(authority)
                    vectors.append([name, instant.isoformat().replace('+00:00', 'Z'),
                                    [local.year, local.month, local.day, local.hour, local.minute, local.second],
                                    int(local.utcoffset().total_seconds())])
        payload = json.dumps({'n': names, 'd': records}, sort_keys=True, separators=(',', ':')).encode()
        encoded = base64.b64encode(payload).decode('ascii')
        lines = [f'// Generated by tool/iana/generate.py. IANA tzdb {VERSION}, public-domain data.',
                 '// Includes 64-bit history and structured POSIX future rules. Do not edit.',
                 f"const tzdataVersion = '{VERSION}';", 'const encodedData =']
        lines += [f"    '{chunk}'" for chunk in textwrap.wrap(encoded, 72)]
        lines[-1] += ';'
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text('\n'.join(lines) + '\n')
        references.parent.mkdir(parents=True, exist_ok=True)
        references.write_text(json.dumps({'version': VERSION, 'vectors': vectors}, separators=(',', ':')) + '\n')
        print(f'{len(names)} names, {len(records)} distinct definitions, {len(payload)} payload bytes, {len(vectors)} reference vectors')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--data', type=Path, required=True)
    parser.add_argument('--code', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=Path('packages/calendar_time/lib/src/iana_data.g.dart'))
    parser.add_argument('--references', type=Path, default=Path('packages/calendar_time/test/fixtures/iana_reference.json'))
    args = parser.parse_args()
    generate(args.data, args.code, args.output, args.references)
