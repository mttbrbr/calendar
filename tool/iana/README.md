# Pinned IANA authority

The upstream timezone 0.11.2 dataset does not evaluate TZif POSIX future tails.
For example, Rome/New York stop supplying seasonal transitions after 2037.
Calendar uses the timezone package's instant/location primitives with its own
resource-scoped definitions generated from the full official IANA distribution.

Data: **2026e**, obtained from the [official release](https://www.iana.org/time-zones/releases/2026e).
The source data is public domain under the distribution's LICENSE. No compiled
IANA C code is distributed in the app. The generator builds the matching official
zic locally and uses its TZif output; it never reads the system timezone database.

Download the two official archives to an ignored tools directory, then run:

```sh
python3 tool/iana/generate.py --data .tools/tzdata2026e.tar.gz --code .tools/tzcode2026e.tar.gz
python3 -m unittest discover -s tool/iana -p 'test_*.py'
```

The generator pins archive SHA-256 values, checks archive paths, parses the 64-bit
TZif section and preserves the future tail as structured rules. An unknown tail
grammar aborts generation. It deduplicates aliases and generates a Dart constant
plus independent Python `zoneinfo` reference vectors: 597 names, 4,776 samples in
2026/2038/2040/2099. The Dart suite must match every sample.

Runtime definitions use annual RRULE where it is exact. Extended transition times
such as `/24`, `/26`, `/50` and `/-1` become RDATEs through iCalendar year 9999;
they must not be approximated with a shifted weekday. Policies reflect the pinned
release, including predictions; political changes require a reviewed data update.

To update: review the IANA release, update VERSION/checksums, regenerate, inspect
data/vector differences, run all tests and perform device/server checks. Do not
silently replace the data from the network at application startup.
