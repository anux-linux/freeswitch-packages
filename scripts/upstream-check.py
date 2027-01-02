#!/usr/bin/env python3
"""Weekly upstream check: newer releases and security advisories.

For every pinned source in versions.env (FreeSWITCH, sofia-sip, spandsp) it
compares the pin with the newest upstream release tag and reads the published
repository security advisories of the upstream repository. Each finding is one
GitHub issue in this repository:

  Upstream: <component> <new version>
  Security: <GHSA id> <component>

An issue is not opened again while one with the same title is open.

Network access goes through `git ls-remote` and `gh api` (GH_TOKEN). The
fixture options replace both, for the tests (scripts/test-upstream-check.sh).
"""

import argparse
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# versions.env prefix -> the name used in issue titles and in --pretend-pin.
COMPONENTS = [
    ("FREESWITCH", "freeswitch"),
    ("SOFIA_SIP", "sofia-sip"),
    ("SPANDSP", "spandsp"),
]

RELEASE_TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
VERSION = re.compile(r"^v?(\d+(?:\.\d+)*)$")
CONSTRAINT = re.compile(r"^(<=|>=|==|=|<|>)?\s*(v?\d+(?:\.\d+)*)$")
OWNER_NOTE_SEVERITIES = ("critical", "high")


class CheckError(Exception):
    pass


def read_versions(path):
    values = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            values[key] = value.strip().strip('"')
    components = []
    for prefix, name in COMPONENTS:
        repo_url = values.get(prefix + "_REPO", "")
        m = re.match(r"^https://github\.com/([\w.-]+)/([\w.-]+?)(?:\.git)?$", repo_url)
        version = values.get(prefix + "_VERSION", "")
        if not m or not VERSION.match(version):
            raise CheckError(f"versions.env: {prefix}_REPO or {prefix}_VERSION missing or malformed")
        components.append({
            "name": name,
            "owner": m.group(1),
            "repo": m.group(2),
            "url": repo_url,
            "version": version,
            "kt": values.get(prefix + "_KT", ""),
            "prefix": prefix,
        })
    return components


def vtuple(text):
    m = VERSION.match(text.strip())
    if not m:
        raise ValueError(text)
    parts = [int(p) for p in m.group(1).split(".")]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)


def newest_release(tags):
    """Newest vX.Y.Z tag; other tag names (v.1.3.12, v1.10.7-rc1) are ignored."""
    releases = []
    for tag in tags:
        m = RELEASE_TAG.match(tag)
        if m:
            releases.append((tuple(int(g) for g in m.groups()), tag[1:]))
    return max(releases)[1] if releases else None


def range_affects(version, spec):
    """True, False, or None when the range cannot be read.

    GitHub writes a range as comma-separated constraints, for example
    "< 1.10.12" or ">= 1.13.0, <= 1.13.16". A bare version means "= version".
    """
    if spec is None or not str(spec).strip():
        return None
    v = vtuple(version)
    for part in str(spec).split(","):
        m = CONSTRAINT.match(part.strip())
        if not m:
            return None
        op = m.group(1) or "="
        try:
            bound = vtuple(m.group(2))
        except ValueError:
            return None
        ok = {
            "<": v < bound, "<=": v <= bound, ">": v > bound, ">=": v >= bound,
            "=": v == bound, "==": v == bound,
        }[op]
        if not ok:
            return False
    return True


def advisory_affects(version, advisory):
    """(affected, reason). affected is True, False or None (unknown)."""
    vulns = advisory.get("vulnerabilities") or []
    if not vulns:
        return None, "the advisory names no affected version range"
    results = [range_affects(version, v.get("vulnerable_version_range")) for v in vulns]
    if any(r is True for r in results):
        return True, None
    if any(r is None for r in results):
        return None, "the affected version range could not be read"
    return False, None


def fetch_tags(component):
    out = subprocess.run(
        ["git", "ls-remote", "--tags", "--refs", component["url"]],
        check=True, capture_output=True, text=True, timeout=120,
    ).stdout
    return [line.split("refs/tags/", 1)[1] for line in out.splitlines() if "refs/tags/" in line]


def gh_json(path):
    out = subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True, timeout=120)
    return json.loads(out.stdout)


def fetch_advisories(component):
    advisories, page = [], 1
    while True:
        batch = gh_json(
            f"repos/{component['owner']}/{component['repo']}/security-advisories"
            f"?state=published&per_page=100&page={page}"
        )
        advisories.extend(batch)
        if len(batch) < 100:
            return advisories
        page += 1


def fetch_open_titles(repo):
    titles, page = set(), 1
    while True:
        batch = gh_json(f"repos/{repo}/issues?state=open&per_page=100&page={page}")
        titles.update(i["title"] for i in batch if "pull_request" not in i)
        if len(batch) < 100:
            return titles
        page += 1


def create_issue(repo, title, body):
    subprocess.run(
        ["gh", "api", "-X", "POST", f"repos/{repo}/issues", "-f", f"title={title}", "-F", "body=@-"],
        input=body, check=True, capture_output=True, text=True, timeout=120,
    )


REBUILD = """\
How to act on it (README, "Versions", "Patches", "Publish"):

1. Bump the pin in `versions.env` (tag, commit, version, `*_KT=1`), or, for a fix that exists only
   as an upstream commit, add that commit as a patch in `patches/<source>/` and bump `*_KT`.
2. Merge, tag `v<FREESWITCH_VERSION>+kt<FREESWITCH_KT>`, approve the `publish` environment.
3. Prove the new packages on the test copy (FP-07 procedure in kulturtelefon-proxy).
4. Production only by replacing the media server (Linear project P-KUL-55, "Zero-downtime
   updates"); fs1 is never updated in place (decision D-6).
"""

OWNER_NOTE = """\
**For the owner:** this advisory is rated {severity}. If it affects a module we build
(`modules.conf`) or the library itself, the owner decides between waiting for the media server
replacement (D-6) and a planned rebuild of fs1 in place in a night window (debate 2027-01-01, R3).
"""


def upstream_issue(component, newest):
    title = f"Upstream: {component['name']} {newest}"
    body = (
        f"{component['owner']}/{component['repo']} has released **{newest}**. "
        f"We build **{component['version']}** (`{component['prefix']}_VERSION` in `versions.env`).\n\n"
        f"Release notes: https://github.com/{component['owner']}/{component['repo']}/releases/tag/v{newest}\n\n"
        + REBUILD
    )
    return title, body


def security_issue(component, advisory, reason):
    ghsa = advisory.get("ghsa_id") or "GHSA-unknown"
    severity = (advisory.get("severity") or "unrated").lower()
    title = f"Security: {ghsa} {component['name']}"
    ranges = "; ".join(
        f"`{v.get('vulnerable_version_range') or '?'}` (fixed in `{v.get('patched_versions') or '?'}`)"
        for v in advisory.get("vulnerabilities") or []
    ) or "none given"
    lines = [
        f"{component['owner']}/{component['repo']} published **{ghsa}**: {advisory.get('summary') or '(no summary)'}",
        "",
        f"- Severity: **{severity}**",
        f"- CVE: {advisory.get('cve_id') or 'none'}",
        f"- Affected versions: {ranges}",
        f"- We build: **{component['version']}**",
        f"- Advisory: {advisory.get('html_url') or 'https://github.com/' + component['owner'] + '/' + component['repo'] + '/security/advisories/' + ghsa}",
        "",
    ]
    if reason:
        lines += [f"Our version could be affected: {reason}. Check it by hand.", ""]
    body = "\n".join(lines)
    if severity in OWNER_NOTE_SEVERITIES:
        body += "\n" + OWNER_NOTE.format(severity=severity) + "\n"
    return title, body + REBUILD


def parse_pretend(values, components):
    names = {c["name"] for c in components}
    pins = {}
    for item in values:
        m = re.match(r"^([a-z-]+)=(\d+\.\d+\.\d+)$", item)
        if not m or m.group(1) not in names:
            raise CheckError(f"--pretend-pin: expected <component>=<X.Y.Z> with one of {sorted(names)}")
        pins[m.group(1)] = m.group(2)
    return pins


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--versions-file", default=os.path.join(ROOT, "versions.env"))
    p.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""),
                   help="owner/name of the repository that gets the issues")
    p.add_argument("--dry-run", action="store_true", help="print the issues instead of opening them")
    p.add_argument("--pretend-pin", action="append", default=[], metavar="COMPONENT=X.Y.Z",
                   help="compare as if this version were pinned (test of the issue path)")
    p.add_argument("--tags-fixture", help="test: JSON {component: [tags]} instead of git ls-remote")
    p.add_argument("--advisories-fixture", help="test: JSON {component: [advisories]} instead of gh api")
    p.add_argument("--open-titles-fixture", help="test: JSON [titles] of open issues instead of gh api")
    args = p.parse_args(argv)

    components = read_versions(args.versions_file)
    for name, version in parse_pretend(args.pretend_pin, components).items():
        for c in components:
            if c["name"] == name:
                c["version"] = version

    def load(path):
        with open(path, encoding="utf-8") as f:
            return json.load(f)

    tags_fx = load(args.tags_fixture) if args.tags_fixture else None
    adv_fx = load(args.advisories_fixture) if args.advisories_fixture else None

    findings = []
    for c in components:
        tags = tags_fx.get(c["name"], []) if tags_fx is not None else fetch_tags(c)
        newest = newest_release(tags)
        if newest is None:
            raise CheckError(f"{c['name']}: no vX.Y.Z release tag upstream")
        print(f"{c['name']}: pinned {c['version']}, newest release {newest}")
        if vtuple(newest) > vtuple(c["version"]):
            findings.append(upstream_issue(c, newest))

        advisories = adv_fx.get(c["name"], []) if adv_fx is not None else fetch_advisories(c)
        for a in advisories:
            if a.get("state", "published") != "published" or a.get("withdrawn_at"):
                continue
            affected, reason = advisory_affects(c["version"], a)
            print(f"{c['name']}: {a.get('ghsa_id')} ({a.get('severity')}) affects {c['version']}: "
                  f"{ {True: 'yes', False: 'no', None: 'unknown'}[affected] }")
            if affected is not False:
                findings.append(security_issue(c, a, reason))

    if args.open_titles_fixture:
        open_titles = set(load(args.open_titles_fixture))
    elif args.dry_run and not args.repo:
        open_titles = set()
    else:
        if not args.repo:
            raise CheckError("--repo or GITHUB_REPOSITORY is needed to look up open issues")
        open_titles = fetch_open_titles(args.repo)

    opened = 0
    for title, body in findings:
        if title in open_titles:
            print(f"already open: {title}")
            continue
        open_titles.add(title)
        if args.dry_run:
            print(f"WOULD OPEN: {title}\n{body}\n--- end of issue ---")
        else:
            create_issue(args.repo, title, body)
            print(f"opened: {title}")
        opened += 1
    print(f"{len(findings)} finding(s), {opened} new issue(s)")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (CheckError, subprocess.CalledProcessError, OSError, ValueError) as e:
        detail = getattr(e, "stderr", None)
        print(f"upstream-check: {e}" + (f"\n{detail}" if detail else ""), file=sys.stderr)
        sys.exit(1)
