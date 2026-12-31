#!/usr/bin/env python3
"""Edit Windows app settings JSON files used by rigz on WSL2.

Usage:
  settings_json.py terminal-get <file>
  settings_json.py terminal-font <file> <face> [--force]
  settings_json.py docker-get <file> <distro>
  settings_json.py docker-wsl <file> <distro>

Prints one status word on stdout: changed | unchanged | kept:<current> | listed | missing | <face>.
Windows Terminal's settings.json is JSON with comments, so it is parsed leniently; a one-time
<file>.wtoolz-bak backup is written before the first change because comments are not preserved.
A file that cannot be read, parsed or written ends the run with 1 and one line on stderr.
"""
import json
import os
import shutil
import sys


def strip_jsonc(text):
    """Remove // and /* */ comments and trailing commas outside of strings."""
    out = []
    i, n = 0, len(text)
    in_str = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 1
            elif c == '"':
                in_str = False
        elif c == '"':
            in_str = True
            out.append(c)
        elif text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
            continue
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            i = n if end < 0 else end + 2
            continue
        elif c in "}]":
            j = len(out) - 1
            while j >= 0 and out[j].isspace():
                j -= 1
            if j >= 0 and out[j] == ",":
                del out[j]
            out.append(c)
        else:
            out.append(c)
        i += 1
    return "".join(out)


def load(path):
    with open(path, encoding="utf-8-sig") as fh:
        return json.loads(strip_jsonc(fh.read()))


def save(path, data):
    backup = path + ".wtoolz-bak"
    if not os.path.exists(backup):
        # The content only: the Windows disk below /mnt/c refuses a change of the times or the
        # mode of a file, so a copy with its metadata fails there.
        shutil.copyfile(path, backup)
    tmp = path + ".rigz-tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(data, fh, indent=4, ensure_ascii=False)
        fh.write("\n")
    os.replace(tmp, path)


def find_key(obj, name):
    """Case-insensitive key lookup; returns the real key or None."""
    for k in obj:
        if k.lower() == name.lower():
            return k
    return None


def terminal_face(data):
    defaults = (data.get("profiles") or {}).get("defaults") or {}
    font = defaults.get("font")
    if isinstance(font, dict) and font.get("face"):
        return font["face"]
    return defaults.get("fontFace") or ""


def cmd_terminal(args):
    cmd, path = args[0], args[1]
    data = load(path)
    current = terminal_face(data)
    if cmd == "terminal-get":
        print(current or "unset")
        return
    face, force = args[2], "--force" in args[3:]
    if current == face:
        print("unchanged")
        return
    if current and not force:
        print("kept:" + current)
        return
    profiles = data.setdefault("profiles", {})
    if isinstance(profiles, list):  # legacy schema: profiles is the list itself
        profiles = data["profiles"] = {"list": profiles}
    defaults = profiles.setdefault("defaults", {})
    defaults.pop("fontFace", None)
    font = defaults.get("font")
    if not isinstance(font, dict):
        font = defaults["font"] = {}
    font["face"] = face
    save(path, data)
    print("changed")


def cmd_docker(args):
    cmd, path, distro = args[0], args[1], args[2]
    data = load(path)
    pascal = os.path.basename(path) == "settings-store.json"
    list_key = find_key(data, "integratedWslDistros") or ("IntegratedWslDistros" if pascal else "integratedWslDistros")
    listed = distro in (data.get(list_key) or [])
    if cmd == "docker-get":
        print("listed" if listed else "missing")
        return
    if listed:
        print("unchanged")
        return
    data[list_key] = list(data.get(list_key) or []) + [distro]
    save(path, data)
    print("changed")


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    try:
        if argv[1].startswith("terminal-"):
            cmd_terminal(argv[1:])
        elif argv[1].startswith("docker-"):
            cmd_docker(argv[1:])
        else:
            sys.exit(__doc__)
    except OSError as err:
        # One line for a person, not a traceback: the caller prints it after the name of the file.
        where = " (%s)" % err.filename if err.filename else ""
        sys.exit("%s%s" % (err.strerror or err, where))
    except ValueError as err:
        sys.exit("the file is not JSON: %s" % err)


if __name__ == "__main__":
    main(sys.argv)
