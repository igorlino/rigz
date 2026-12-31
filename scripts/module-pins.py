#!/usr/bin/env python3
"""The downloads that rigz pins with a sha256: which are behind their source, and raise one.

Renovate does not raise these pins: each has a hash for each file, and the version, the address
and the hash must change together. A pin is an object with "version" and "files" in
modules/*/data/downloads.json, or in the "download" of an app in modules/*/data/apps.*.json.

Usage:
    module-pins.py stale [--json]
        List every pin with the newest release of its repository on GitHub, or, when the pin is
        a commit, the newest commit of that file; with the age and the publisher of the newest.
        A download from another host is listed as "by hand". It changes nothing.
    module-pins.py raise <name> [<version>] [--young]
        Download each file of the pin at the newest version, or at <version>, into a temporary
        folder, and write the new version, addresses, sha256 and sizes: into the file of the pin,
        and into every other file that holds the old address or the old hash. No downloaded file
        is run. It refuses a release that is younger than 3 days, unless --young is given.
        The hash proves that every machine gets the file that was downloaded here, not that the
        file is good: judge the release first (docs/design.md, "Upstream updates").

Exit codes: 0 done (stale: every pin that can be checked is the newest), 1 a pin is behind, or a
raise failed and nothing was written, 2 wrong arguments, a source that could not be read, or gh
is missing. Needs git, and gh for a source on GitHub. Standard library only. Run it from the root.
"""
import datetime
import glob
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request

RAW = re.compile("^" + re.escape("https://raw.githubusercontent.com/") + r"([^/]+)/([^/]+)/([^/]+)/(.+)$")
RELEASE = re.compile("^" + re.escape("https://github.com/") + r"([^/]+)/([^/]+)/releases/download/([^/]+)/")
COMMIT = re.compile(r"^[0-9a-f]{40}$")
MIN_AGE_DAYS = 3


class Pin:
    def __init__(self, path, name, entry):
        self.path, self.name, self.version = path, name, entry.get("version", "")
        self.files = [entry["files"][target] for target in sorted(entry["files"])]
        self.url = self.files[0]["url"]


def pins():
    """Every pin of the checkout."""
    found = []
    for path in sorted(glob.glob("modules/*/data/downloads.json")):
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        for name, entry in sorted(data.get("downloads", {}).items()):
            if hashed(entry):
                found.append(Pin(path, name, entry))
    for path in sorted(glob.glob("modules/*/data/apps.*.json")):
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        for app in data if isinstance(data, list) else data.get("apps", []):
            if isinstance(app, dict) and hashed(app.get("download")):
                found.append(Pin(path, app.get("key", "?"), app["download"]))
    return found


def hashed(entry):
    files = entry.get("files") if isinstance(entry, dict) else None
    return isinstance(files, dict) and bool(files) and all(
        isinstance(f, dict) and isinstance(f.get("url"), str) and "sha256" in f for f in files.values())


def gh(path, query):
    """One answer of the GitHub API as JSON, or None when the call fails."""
    done = subprocess.run(["gh", "api", path, "--jq", query], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if done.returncode:
        return None
    try:
        return json.loads(done.stdout.decode("utf-8", "replace"))
    except ValueError:
        return None


def source(url):
    """(pinned, newest) of an address: newest is {"ref", "date", "by"}, or None when it cannot be
    read. pinned is None for an address that is not on GitHub."""
    raw, release = RAW.match(url), RELEASE.match(url)
    if raw and COMMIT.match(raw[3]):
        path = urllib.parse.quote(urllib.parse.unquote(raw[4]))
        new = gh("repos/%s/%s/commits?path=%s&per_page=1" % (raw[1], raw[2], path),
                 ".[0] | {ref: .sha, date: .commit.committer.date, by: (.author.login // .commit.author.name)}")
        # The newest commit that changed the file is not always the pinned one: a pin can name a
        # later commit of the branch, at which the file is the same. The pin is behind only when
        # that commit is not in its history.
        if new and new.get("ref") and new["ref"] != raw[3]:
            diff = gh("repos/%s/%s/compare/%s...%s" % (raw[1], raw[2], new["ref"], raw[3]), "{status: .status}")
            if diff and diff.get("status") in ("ahead", "identical"):
                new["ref"] = raw[3]
        return raw[3], new
    if raw or release:
        owner, repo, ref = (raw or release).groups()[:3]
        return ref, gh("repos/%s/%s/releases/latest" % (owner, repo),
                       "{ref: .tag_name, date: .published_at, by: .author.login}")
    return None, None


def age_days(date):
    try:
        then = datetime.datetime.strptime(date, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
    except (TypeError, ValueError):
        return None
    return (datetime.datetime.now(datetime.timezone.utc) - then).days


def short(ref):
    return ref[:12] if COMMIT.match(ref or "") else ref


def bare(ref):
    return ref[1:] if re.match(r"^v\d", ref or "") else ref


def need_gh():
    try:
        subprocess.run(["gh", "--version"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    except (OSError, subprocess.CalledProcessError):
        sys.stderr.write("error: gh is not on PATH\n")
        sys.exit(2)


def stale(as_json):
    need_gh()
    rows = []
    for pin in pins():
        pinned, new = source(pin.url)
        row = {"file": pin.path, "name": pin.name, "pinned": pinned, "newest": None, "age_days": None, "by": None, "url": pin.url}
        if pinned is None:
            row["state"] = "by hand"
        elif not new or not new.get("ref"):
            row["state"] = "unknown"
        else:
            row.update(newest=new["ref"], age_days=age_days(new.get("date")), by=new.get("by"))
            row["state"] = "newest" if new["ref"] == pinned else "behind"
        rows.append(row)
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
                young = row["age_days"] is not None and row["age_days"] < MIN_AGE_DAYS
                detail = "  %s -> %s, %s days old, by %s%s" % (
                    short(row["pinned"]), short(row["newest"]), row["age_days"], row["by"],
                    " (younger than %d days: wait)" % MIN_AGE_DAYS if young else "")
            elif row["state"] == "newest":
                detail = "  %s" % short(row["pinned"])
            elif row["state"] == "by hand":
                detail = "  %s" % urllib.parse.urlsplit(row["url"]).netloc
            print("%-8s %-20s %s%s" % (row["state"], row["name"], row["file"], detail))
        count = {state: sum(1 for row in rows if row["state"] == state) for state in ("behind", "unknown", "by hand")}
        print("\n%d pins: %d behind, %d that could not be read, %d to check by hand." % (len(rows), count["behind"], count["unknown"], count["by hand"]))
        if count["behind"]:
            print("Judge a release before you raise its pin (docs/design.md, \"Upstream updates\"); then: just pin-raise <name>")
    if any(row["state"] == "unknown" for row in rows):
        return 2
    return 1 if any(row["state"] == "behind" for row in rows) else 0


def fail(text, code=1):
    sys.stderr.write("error: %s\n" % text)
    sys.exit(code)


def raise_pin(name, version, young):
    matches = [pin for pin in pins() if pin.name == name]
    if len(matches) != 1:
        fail("%d pins are named %s; the names are: %s" % (len(matches), name, ", ".join(sorted(p.name for p in pins()))), 2)
    pin = matches[0]
    pinned, _ = source(pin.url)
    if pinned is None:
        # Not on GitHub: the version is a part of the address, and a person names the new one.
        pinned = pin.version
        if not version:
            fail("%s is not from GitHub: name the new version, and check the address that results" % name, 2)
    if not version:
        need_gh()
        _, new = source(pin.url)
        if not new or not new.get("ref"):
            fail("the source of %s could not be read" % name, 2)
        version = new["ref"]
        days = age_days(new.get("date"))
        print("newest: %s, %s days old, by %s" % (short(version), days, new.get("by")))
        if days is not None and days < MIN_AGE_DAYS and not young:
            fail("this release is younger than %d days; wait, or give --young when you have a reason" % MIN_AGE_DAYS)
    if bare(version) == bare(pinned):
        print("%s is at %s already." % (name, short(pinned)))
        return 0
    if not pinned or bare(pinned) not in pin.url:
        fail("the address of %s does not hold its version %s; raise this pin by hand" % (name, pinned), 2)

    # The new address of each file, then its bytes: hashed and counted, never run.
    changes = []
    with tempfile.TemporaryDirectory() as folder:
        for number, entry in enumerate(pin.files):
            # Without the "v": the address keeps the form it has, with the letter or without.
            url = entry["url"].replace(bare(pinned), bare(version))
            if urllib.parse.urlsplit(url).scheme not in ("https", "file"):
                fail("%s is not an https address" % url)
            digest, size = hashlib.sha256(), 0
            try:
                with urllib.request.urlopen(url, timeout=120) as answer, open("%s/%d" % (folder, number), "wb") as out:
                    for block in iter(lambda: answer.read(1 << 20), b""):
                        digest.update(block)
                        size += len(block)
                        out.write(block)
            except (OSError, ValueError) as error:
                fail("%s: %s; nothing was written" % (url, error))
            changes.append((entry, url, digest.hexdigest(), size))
            print("  %s  %d bytes  %s" % (digest.hexdigest(), size, url))

    # The file of the pin: from the name of the entry on, the first version, and the first of each
    # address, hash and size. Another pin of the file may hold the same file, and stays.
    with open(pin.path, encoding="utf-8") as handle:
        text = handle.read()
    start = max(text.find('"%s": {' % name), text.find('"key": "%s"' % name))

    def swap(old, new, after):
        """The text with the first old after a place replaced, and the place behind it."""
        nonlocal text
        where = text.find(old, after)
        if where < 0:
            fail("%s: %s is not below the entry of %s; raise this pin by hand" % (pin.path, old, name), 2)
        text = text[:where] + new + text[where + len(old):]
        return where + len(new)

    if start < 0:
        fail("%s: the entry of %s is not in the form this script reads; raise it by hand" % (pin.path, name), 2)
    new_version = ("v" if pin.version != bare(pin.version) else "") + bare(version)
    start = swap('"version": "%s"' % pin.version, '"version": "%s"' % new_version, start)
    for entry, url, digest, size in changes:
        place = swap('"%s"' % entry["url"], '"%s"' % url, start)
        swap('"%s"' % entry["sha256"], '"%s"' % digest, place)
        if "size" in entry:
            swap('"size": %d' % entry["size"], '"size": %d' % size, place)
    written = {pin.path: text}

    # Every file that repeats the pin: a bootstrap script runs before rigz and holds its own copy.
    listed = subprocess.run(["git", "ls-files", "-co", "--exclude-standard"], stdout=subprocess.PIPE, check=False)
    if listed.returncode:
        fail("git could not list the files; run this from the root of the checkout", 2)
    for path in listed.stdout.decode("utf-8", "replace").splitlines():
        try:
            with open(path, encoding="utf-8") as handle:
                body = handle.read()
        except (OSError, UnicodeDecodeError):
            continue
        if path == pin.path:
            continue
        new = body
        for entry, url, digest, _ in changes:
            if entry["url"] in new or entry["sha256"] in new:
                new = new.replace(entry["url"], url).replace(entry["sha256"], digest)
                if COMMIT.match(pinned):
                    new = new.replace(pinned, version)  # a copy names the commit in a variable
        if new != body:
            written[path] = new
    for path, body in written.items():
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(body)
    print("%s: %s -> %s, in: %s" % (name, short(pinned), short(version), ", ".join(sorted(written))))
    print("Next: read the changes (git diff), and run: just ci")
    return 0


def main():
    args = sys.argv[1:]
    if args[:1] == ["stale"] and args[1:] in ([], ["--json"]):
        return stale(args[1:] == ["--json"])
    if args[:1] == ["raise"]:
        words = [a for a in args[1:] if a != "--young"]
        if 1 <= len(words) <= 2 and not any(w.startswith("-") for w in words):
            return raise_pin(words[0], words[1] if len(words) == 2 else None, "--young" in args)
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
