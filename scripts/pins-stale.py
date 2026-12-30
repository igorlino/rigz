#!/usr/bin/env python3
"""The downloads that rigz pins with a sha256, and whether their source has a newer one.

Renovate does not raise these pins: each has a hash for each file, and a person changes the
version, the address and the hash together. This script only reports; it changes nothing and
downloads no file. Run it before a release (just pins-stale).

It reads every modules/*/data/downloads.json, and the files with a sha256 in
modules/*/data/apps.*.json. A download from GitHub is compared with the newest release of its
repository, or, when the pin is a commit, with the newest commit of that file. A download from
another host is listed as "by hand".

Usage: pins-stale.py [--json]
Exit codes: 0 every pin that can be checked is the newest, 1 a pin is behind, 2 an error.
Needs gh (it reads public data of GitHub, with your sign-in for the rate limit). Standard library only.
"""
import glob
import json
import re
import subprocess
import sys
import urllib.parse

RAW = re.compile("^" + re.escape("https://raw.githubusercontent.com/") + r"([^/]+)/([^/]+)/([^/]+)/(.+)$")
RELEASE = re.compile("^" + re.escape("https://github.com/") + r"([^/]+)/([^/]+)/releases/download/([^/]+)/")
COMMIT = re.compile(r"^[0-9a-f]{40}$")


def gh(path, query):
    """One value of the GitHub API, or None when the call fails."""
    done = subprocess.run(["gh", "api", path, "--jq", query], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if done.returncode:
        return None
    return done.stdout.decode("utf-8", "replace").strip() or None


def newest(url):
    """(pinned, newest) of the address of a download; newest is None when it cannot be read."""
    raw = RAW.match(url)
    if raw:
        owner, repo, ref, path = raw.groups()
        if COMMIT.match(ref):
            return ref, gh("repos/%s/%s/commits?path=%s&per_page=1" % (owner, repo, urllib.parse.quote(urllib.parse.unquote(path))), ".[0].sha")
        return ref, gh("repos/%s/%s/releases/latest" % (owner, repo), ".tag_name")
    release = RELEASE.match(url)
    if release:
        owner, repo, tag = release.groups()
        return tag, gh("repos/%s/%s/releases/latest" % (owner, repo), ".tag_name")
    return None, None


def entries():
    """(file, name, address) of each pinned download, one for each name and address."""
    seen = set()
    for path in sorted(glob.glob("modules/*/data/downloads.json")):
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        for name, entry in sorted(data.get("downloads", {}).items()):
            for target in sorted(entry.get("files", {})):
                url = entry["files"][target].get("url", "")
                yield path, name, url
                break
    for path in sorted(glob.glob("modules/*/data/apps.*.json")):
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        for name, url in sorted(with_hash(data, "")):
            # One line for an app, not one for each architecture.
            key = (path, re.sub(r"/[^/]*$", "", url))
            if key not in seen:
                seen.add(key)
                yield path, name, url


def with_hash(node, name):
    """(name, address) of every object below node that has a sha256 and an address."""
    if isinstance(node, dict):
        # An app of the catalog has its name in "key".
        if isinstance(node.get("key"), str):
            name = node["key"]
        if "sha256" in node and isinstance(node.get("url"), str):
            yield name or "?", node["url"]
        for value in node.values():
            yield from with_hash(value, name)
    elif isinstance(node, list):
        for value in node:
            yield from with_hash(value, name)


def main():
    as_json = sys.argv[1:] == ["--json"]
    if sys.argv[1:] and not as_json:
        sys.stderr.write(__doc__)
        return 2
    if subprocess.run(["gh", "--version"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
        sys.stderr.write("error: gh is not on PATH\n")
        return 2
    rows = []
    for path, name, url in entries():
        pinned, new = newest(url)
        if pinned is None:
            state = "by hand"
        elif new is None:
            state = "unknown"
        elif new == pinned:
            state = "newest"
        else:
            state = "behind"
        rows.append({"file": path, "name": name, "pinned": pinned, "newest": new, "state": state, "url": url})
    if not rows:
        sys.stderr.write("error: no pinned download found; run this from the root of the checkout\n")
        return 2
    if as_json:
        json.dump(rows, sys.stdout, indent=2)
        sys.stdout.write("\n")
    else:
        for row in rows:
            detail = ""
            if row["state"] == "behind":
                detail = "  %s -> %s" % (short(row["pinned"]), short(row["newest"]))
            elif row["state"] == "newest":
                detail = "  %s" % short(row["pinned"])
            elif row["state"] == "by hand":
                detail = "  %s" % urllib.parse.urlsplit(row["url"]).netloc
            print("%-8s %-22s %s%s" % (row["state"], row["name"], row["file"], detail))
        count = {state: sum(1 for row in rows if row["state"] == state) for state in ("behind", "unknown", "by hand")}
        print("\n%d pins: %d behind, %d that could not be read, %d to check by hand." % (len(rows), count["behind"], count["unknown"], count["by hand"]))
    if any(row["state"] == "unknown" for row in rows):
        return 2
    return 1 if any(row["state"] == "behind" for row in rows) else 0


def short(ref):
    return ref[:12] if COMMIT.match(ref or "") else ref


if __name__ == "__main__":
    sys.exit(main())
