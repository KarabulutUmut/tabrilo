"""Time first and repeated DOCX → PDF via the installed app's sandboxed rendering worker."""
from pathlib import Path
import hashlib
import json
import subprocess
import sys
import time

app, engine, fixture = map(Path, sys.argv[1:])
worker = app / "Contents/Helpers/OfficeWorker.app/Contents/MacOS/TabriloOfficeWorker"
data = fixture.read_bytes()
times = []
for _ in range(2):
    started = time.monotonic()
    pdf = subprocess.run([worker, "docx", engine / "Contents/MacOS/soffice"], input=data,
                         capture_output=True, check=True, timeout=130).stdout
    times.append(time.monotonic() - started)
    assert pdf.startswith(b"%PDF-") and b"%%EOF" in pdf[-1024:]
assert fixture.read_bytes() == data
print(json.dumps(dict(firstWorkerPDFSeconds=times[0], repeatWorkerPDFSeconds=times[1],
                      inputSHA256=hashlib.sha256(data).hexdigest())))
