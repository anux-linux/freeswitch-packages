#!/usr/bin/env python3
"""Remove binary packages from FreeSWITCH's generated debian/control that
could never be installed from our repository.

Removed: the metapackages (freeswitch-meta-*), the freeswitch-all bundle,
the Python and Perl bindings of the event socket library (python-esl,
libesl-perl: the gateway speaks the event socket protocol over TCP, and the
Perl binding would need libperl-dev, which upstream gets only through
mod_perl's build dependencies), and every package whose Depends or Pre-Depends names a freeswitch package
that is not built (repeated until nothing changes). Prints what it removed.

Usage: prune-control.py debian/control debian/modules.conf
"""
import re
import sys

ALWAYS_DROP = re.compile(r"^(freeswitch-meta-.*|freeswitch-all|freeswitch-all-dbg|python-esl|libesl-perl)$")
DEP_FIELDS = ("Depends", "Pre-Depends")


def parse(text):
    """Split control text into stanzas: (raw text, {field: value})."""
    stanzas = []
    for raw in re.split(r"\n\s*\n", text.strip("\n")):
        fields, key = {}, None
        for line in raw.split("\n"):
            if line.startswith("#"):
                continue
            if line[:1] in (" ", "\t") and key:
                fields[key] += "\n" + line
            elif ":" in line:
                key, _, value = line.partition(":")
                key = key.strip()
                fields[key] = value.strip()
        stanzas.append((raw, fields))
    return stanzas


def fs_deps(fields):
    """Names of freeswitch packages in Depends/Pre-Depends, as a list of
    alternatives groups (each group is satisfied by any one name)."""
    groups = []
    for field in DEP_FIELDS:
        value = fields.get(field, "")
        for group in value.replace("\n", " ").split(","):
            names = []
            for alt in group.split("|"):
                m = re.match(r"\s*([a-z0-9][a-z0-9+.-]*)", alt)
                if m:
                    names.append(m.group(1))
            if names and all(n.startswith(("freeswitch", "libfreeswitch")) for n in names):
                groups.append(names)
    return groups


def main():
    control_path = sys.argv[1]
    with open(control_path, encoding="utf-8") as f:
        stanzas = parse(f.read())
    # Comment blocks and the source stanza have no Package field; keep them.
    binaries = [s for s in stanzas if "Package" in s[1]]
    keep = {s[1]["Package"]: s for s in binaries if not ALWAYS_DROP.match(s[1]["Package"])}
    dropped = sorted(s[1]["Package"] for s in binaries if ALWAYS_DROP.match(s[1]["Package"]))

    changed = True
    while changed:
        changed = False
        for name, (_, fields) in list(keep.items()):
            for group in fs_deps(fields):
                if not any(n in keep for n in group):
                    del keep[name]
                    dropped.append(name)
                    changed = True
                    break

    out = [raw for raw, fields in stanzas if "Package" not in fields or fields["Package"] in keep]
    with open(control_path, "w", encoding="utf-8") as f:
        f.write("\n\n".join(out) + "\n")
    print("prune-control: removed " + ", ".join(sorted(dropped)), file=sys.stderr)
    print(f"prune-control: kept {len(keep)} binary packages", file=sys.stderr)


if __name__ == "__main__":
    main()
