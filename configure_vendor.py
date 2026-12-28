"""Create a local Vendor Mode verifier. Do not distribute this build-specific file."""
import getpass
import hashlib
import os
from pathlib import Path
import plistlib
import tempfile


def configure(code):
    if not code or code.strip() != code or len(code.encode("utf-8")) > 256:
        raise ValueError("Enter a nonempty code without surrounding spaces.")
    salt = os.urandom(16)
    verifier = hashlib.pbkdf2_hmac('sha256', code.encode('utf-8'), salt, 600000)
    directory = Path(__file__).resolve().parent / 'LinkGo Voice'
    with tempfile.NamedTemporaryFile(dir=directory, delete=False) as f:
        plistlib.dump({'salt': salt, 'verifier': verifier}, f)
    os.replace(f.name, directory / 'VendorAccess.plist')


if __name__ == '__main__':
    code = getpass.getpass('New local Vendor Mode code for this build: ')
    if code != getpass.getpass('Confirm code: '):
        raise SystemExit("Codes do not match. No change was made.")
    configure(code)
