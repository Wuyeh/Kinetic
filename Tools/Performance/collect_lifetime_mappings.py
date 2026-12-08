#!/usr/bin/env python3
"""Read opt-in benchmark markers and sample only its explicitly named test PID."""
import pathlib, re, subprocess, sys, time
log = pathlib.Path(sys.argv[1])
out = pathlib.Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
seen = set()
end = time.monotonic() + 1800
while time.monotonic() < end:
    content = log.read_text(errors='replace') if log.exists() else ''
    for pid, phase in re.findall(r'^KINETIC_LIFETIME_MAPPING (\d+) ([a-z0-9-]+)$', content, re.M):
        if (pid, phase) in seen:
            continue
        seen.add((pid, phase))
        # Validate executable identity. Never select a PID from an app-name query.
        proc = subprocess.run(['/bin/ps', '-p', pid, '-o', 'comm='], capture_output=True, text=True)
        if '/Build/Products/Debug/Kinetic.app/Contents/MacOS/Kinetic' not in proc.stdout:
            raise SystemExit('Marker PID is not the opted-in Kinetic test host')
        result = subprocess.run(['/usr/bin/vmmap', '-summary', pid], capture_output=True, text=True, timeout=15)
        (out / (phase + '.txt')).write_text(result.stdout + result.stderr)
        print(f'{phase}: vmmap exit {result.returncode}', flush=True)
    if '** TEST SUCCEEDED **' in content or '** TEST FAILED **' in content:
        break
    time.sleep(0.5)
if not seen:
    raise SystemExit('No diagnostic markers observed')
