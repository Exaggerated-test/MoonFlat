"""Check inline Markdown links against the files Mooncakes actually serves."""

import posixpath
import re
import sys
from urllib.parse import unquote, urlsplit
from zipfile import ZipFile


def check(archive):
    errors = []
    with ZipFile(archive) as package:
        files = {item.filename for item in package.infolist() if not item.is_dir()}
        for doc in sorted(name for name in files if name.endswith(".md")):
            text = package.read(doc).decode("utf-8")
            # The project's Markdown uses inline links and images. A directory
            # may exist on GitHub but has no index on the source asset server.
            for match in re.finditer(r"\]\(([^)\s]+)\)", text):
                url = urlsplit(match[1])
                if url.scheme or url.netloc or not url.path:
                    continue
                target = posixpath.join(posixpath.dirname(doc), unquote(url.path))
                if posixpath.normpath(target) not in files:
                    line = text.count("\n", 0, match.start()) + 1
                    errors.append(f"{doc}:{line} missing from package: {match[1]}")
    return errors


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Pass a source archive from moon package")
    failures = [error for path in sys.argv[1:] for error in check(path)]
    if failures:
        sys.exit("\n".join(failures))
    print("All relative documentation links resolve to packaged files.")
