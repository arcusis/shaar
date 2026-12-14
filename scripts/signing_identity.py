#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Print the SHA-1 hash of the valid signing identity with a name that expires last.

A team can hold several Developer ID Application certificates with the same name, for
example while it renews one before the old one expires. codesign refuses a name that
matches more than one identity, so release.sh signs with the hash this script prints.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from datetime import datetime


CERTIFICATE_PATTERN = re.compile(
    r"SHA-1 hash: ([0-9A-F]{40})\s.*?(-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----)",
    re.S,
)
VALID_IDENTITY_PATTERN = re.compile(r'^\s*\d+\)\s+([0-9A-F]{40})\s+"(.+)"\s*$', re.M)


def certificates_by_hash(find_certificate_output: str) -> dict[str, str]:
    """Map each SHA-1 hash in `security find-certificate -a -Z -p` output to its PEM."""
    return dict(CERTIFICATE_PATTERN.findall(find_certificate_output))


def valid_identity_hashes(find_identity_output: str, name: str) -> set[str]:
    """Hashes of identities named `name` in `security find-identity -v` output."""
    return {
        sha1 for sha1, identity in VALID_IDENTITY_PATTERN.findall(find_identity_output)
        if identity == name
    }


def expiration(pem: str) -> datetime:
    result = subprocess.run(
        ["openssl", "x509", "-noout", "-enddate"],
        input=pem, capture_output=True, text=True, check=True,
    )
    value = result.stdout.strip().removeprefix("notAfter=")
    return datetime.strptime(value, "%b %d %H:%M:%S %Y %Z")


def latest_identity(certificates: dict[str, str], valid: set[str], expires) -> str | None:
    """The valid identity hash whose certificate expires last, or None."""
    candidates = [sha1 for sha1 in certificates if sha1 in valid]
    if not candidates:
        return None
    return max(candidates, key=lambda sha1: expires(certificates[sha1]))


def security(*arguments: str) -> str:
    return subprocess.run(
        ["security", *arguments], capture_output=True, text=True, check=True
    ).stdout


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", help="Full identity name, as codesign shows it.")
    name = parser.parse_args().name
    try:
        certificates = certificates_by_hash(
            security("find-certificate", "-a", "-Z", "-p", "-c", name)
        )
        valid = valid_identity_hashes(security("find-identity", "-v", "-p", "codesigning"), name)
        chosen = latest_identity(certificates, valid, expiration)
    except subprocess.CalledProcessError:
        chosen = None
    if chosen is None:
        sys.exit(f"error: no valid signing identity named {name!r} in the keychain search list.")
    print(chosen)


if __name__ == "__main__":
    main()
