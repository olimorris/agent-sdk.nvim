#!/usr/bin/env python3
"""Find, record and archive the architecture decisions in this folder.

  find <topic|path>...   decisions that apply to a topic, file or folder
  topics                 every topic, with how many decisions it has
  history <number>       what a decision replaced, was replaced by and was changed by
  new "<title>" ...      record a decision (see: new --help)
  sync                   archive superseded files, fix links, rebuild index.json
  check                  exit 1 if anything is out of date or invalid
  renumber <file>        give a file the next free number, after a clash

Each decision is NNNN-name.md in this folder. Its frontmatter holds date, topics
and paths, plus supersedes (replaces all of) or amends (replaces part of).
"sync" derives superseded_by, amended_by, superseded/ and index.json from those.
"status: proposed" marks a decision that isn't in force yet. Delete it on acceptance.
"""

from __future__ import annotations

import argparse
import datetime
import difflib
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import NoReturn

ADR_DIR = Path(__file__).resolve().parent
ARCHIVE = ADR_DIR / "superseded"
INDEX = ADR_DIR / "index.json"
FILENAME = re.compile(r"^(?:adr[-_]?)?(\d+)[-_].+\.md$", re.IGNORECASE)
FRONTMATTER = re.compile(r"\A---\n(.*?)^---\n", re.DOTALL | re.MULTILINE)
LINK = re.compile(r"(\]\()([^)#\s]+)((?:#[^)\s]*)?\))")
TOPIC = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
GLOB_TOKENS = {"**/": "(?:.*/)?", "**": ".*", "*": "[^/]*", "?": "[^/]"}

TEMPLATE = """
# {title}

## Context

TODO: the problem and the constraints that shaped the choice.

## Decision

TODO: what we do now, as rules someone can follow.

## Alternatives rejected

TODO: each serious option, and the reason it lost.

## Consequences

TODO: what gets easier, what gets harder, and what must stay true.
"""


def fail(message: str) -> NoReturn:
    sys.exit(f"error: {message}")


def git(*args: str) -> str | None:
    try:
        result = subprocess.run(
            ["git", "-C", str(ADR_DIR), *args], capture_output=True, text=True
        )
    except FileNotFoundError:
        return None
    return result.stdout if result.returncode == 0 else None


ROOT = Path((git("rev-parse", "--show-toplevel") or str(ADR_DIR.parent.parent)).strip()).resolve()


def repo_files() -> list[str]:
    """Every tracked or unignored file that exists, relative to the repo root."""
    listed = git("ls-files", "-z", "--cached", "--others", "--exclude-standard", "--full-name", str(ROOT))
    if listed is None:
        fail("run this inside a git repository")
    return sorted({name for name in listed.split("\0") if name and (ROOT / name).is_file()})


def parse_list(value: str) -> list[str]:
    parts = value.strip().strip("[]").split(",")
    return [part.strip().strip("\"'") for part in parts if part.strip()]


def parse_frontmatter(block: str) -> dict[str, list[str]]:
    fields: dict[str, list[str]] = {}
    key = None
    for line in block.splitlines():
        item = re.match(r"\s*-\s+(.+)", line)
        pair = re.match(r"([a-z_]+):(.*)", line)
        if item and key:
            fields[key].extend(parse_list(item[1]))
        elif pair:
            key = pair[1]
            fields[key] = parse_list(pair[2])
    return fields


def number_of(name: str) -> int:
    match = FILENAME.match(name)
    if match is None:
        fail(f"{name} must look like 0001-short-name.md")
    return int(match[1])


class Decision:
    def __init__(self, path: Path):
        self.path = path
        self.text = path.read_text(encoding="utf-8")
        self.number = number_of(path.name)
        self.label = f"{self.number:04d}"
        block = FRONTMATTER.match(self.text)
        self.has_frontmatter = block is not None
        fields = parse_frontmatter(block[1]) if block else {}
        self.date = (fields.get("date") or [""])[0]
        self.topics = fields.get("topics", [])
        self.paths = fields.get("paths", [])
        self.status = (fields.get("status") or [""])[0]
        self.proposed = self.status == "proposed"
        self.bad_references: list[str] = []
        self.supersedes = self.numbers(fields.get("supersedes", []))
        self.amends = self.numbers(fields.get("amends", []))
        heading = re.search(r"^# (.+)$", self.text, re.MULTILINE)
        title = heading[1].strip() if heading else ""
        self.title = re.sub(r"^ADR[- ]?\d+\s*[:.-]\s*", "", title, flags=re.IGNORECASE)
        self.superseded_by: list[int] = []
        self.amended_by: list[int] = []

    def numbers(self, values: list[str]) -> list[int]:
        found = []
        for value in values:
            match = re.fullmatch(r"(?:ADR[- ]?)?(\d+)", value, re.IGNORECASE)
            if match:
                found.append(int(match[1]))
            else:
                self.bad_references.append(value)
        return found


def load() -> list[Decision]:
    """All decisions, with the reverse of supersedes and amends filled in."""
    files = [*ADR_DIR.glob("*.md"), *ARCHIVE.glob("*.md")]
    decisions = sorted(
        (Decision(path) for path in files if FILENAME.match(path.name)),
        key=lambda decision: (decision.number, decision.path.name),
    )
    by_number = {decision.number: decision for decision in decisions}
    for decision in decisions:
        if decision.proposed:
            continue
        for number in decision.supersedes:
            if number in by_number:
                by_number[number].superseded_by.append(decision.number)
        for number in decision.amends:
            if number in by_number:
                by_number[number].amended_by.append(decision.number)
    return decisions


def relative(path: Path) -> str:
    return Path(os.path.relpath(path, ROOT)).as_posix()


def glob_regex(glob: str) -> re.Pattern[str]:
    """** crosses folders, * and ? don't, and a plain folder covers its contents."""
    glob = re.sub(r"^\./", "", glob)
    out = ""
    for token in re.findall(r"\*\*/|\*\*|\*|\?|[^*?]+", glob.rstrip("/")):
        out += GLOB_TOKENS[token] if token in GLOB_TOKENS else re.escape(token)
    return re.compile(out + r"(?:/.*)?\Z")


def live(number: int, by_number: dict[int, Decision], seen: frozenset[int] = frozenset()) -> list[Decision]:
    """The decision, or whatever replaced it if it's superseded."""
    decision = by_number.get(number)
    if decision is None or number in seen:
        return []
    if not decision.superseded_by:
        return [decision]
    return [found for next_ in decision.superseded_by for found in live(next_, by_number, seen | {number})]


def describe(decision: Decision, by_number: dict[int, Decision], listed: set[Path]) -> str:
    """The decision and its related ones, which are only numbers if they're listed themselves."""

    def refer(verb: str, found: Decision) -> list[str]:
        if found.path in listed:
            return [f"  {verb} {found.label}"]
        return [f"  {verb} {found.label} {found.title}", f"    {relative(found.path)}"]

    marker = " (proposed, not in force)" if decision.proposed else ""
    lines = [f"{decision.label} {decision.title}{marker}", f"  {relative(decision.path)}"]
    changed_by = {found.number: found for number in decision.amended_by for found in live(number, by_number)}
    for number, found in sorted(changed_by.items()):
        if number != decision.number:
            lines += refer("changed in part by", found)
    for number in decision.amends:
        for found in live(number, by_number):
            if found is not decision:
                replaced = "" if found.number == number else f"{number:04d}, since replaced by "
                verb = "would change part of" if decision.proposed else "changes part of"
                lines += refer(f"{verb} {replaced}".rstrip(), found)
    return "\n".join(lines)


def topic_counts(decisions: list[Decision]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for decision in decisions:
        if not decision.superseded_by:
            for topic in decision.topics:
                counts[topic] = counts.get(topic, 0) + 1
    return dict(sorted(counts.items()))


def find(args: argparse.Namespace) -> None:
    decisions = load()
    by_number = {decision.number: decision for decision in decisions}
    active = [decision for decision in decisions if not decision.superseded_by]
    topics = topic_counts(decisions)
    files = repo_files()
    matched: set[Path] = set()
    uncovered = []
    for query in args.query:
        if query in topics:
            hits = [decision for decision in active if query in decision.topics]
        elif "/" in query or "." in query or "*" in query or Path(query).exists():
            target = relative(Path(os.path.abspath(query)))
            if target.startswith(".."):
                fail(f"{query} is outside the repository")
            inside = glob_regex("**" if target == "." else target)
            # The target itself counts, so a file that doesn't exist yet still matches
            candidates = [target, *(name for name in files if inside.match(name))]
            hits = [
                decision
                for decision in active
                if any(regex.match(name) for regex in map(glob_regex, decision.paths) for name in candidates)
            ]
        else:
            close = difflib.get_close_matches(query, topics, n=3, cutoff=0.5)
            hint = f"Did you mean {', '.join(close)}? " if close else ""
            fail(f"no topic or path called {query}. {hint}Topics: {', '.join(topics) or 'none yet'}")
        if not hits:
            uncovered.append(query)
        matched.update(decision.path for decision in hits)
    for decision in active:
        if decision.path in matched:
            print(describe(decision, by_number, matched))
    if uncovered:
        print(f"No decisions cover: {', '.join(uncovered)}")


def list_topics(_: argparse.Namespace) -> None:
    for topic, count in topic_counts(load()).items():
        print(f"{topic} ({count})")


def history(args: argparse.Namespace) -> None:
    decisions = load()
    by_number = {decision.number: decision for decision in decisions}
    if args.number not in by_number:
        fail(f"there is no decision {args.number}")
    queue, chain = [args.number], set()
    while queue:
        number = queue.pop()
        if number not in chain and number in by_number:
            chain.add(number)
            queue += by_number[number].supersedes + by_number[number].superseded_by
    related = set(chain)
    for number in chain:
        related.update(by_number[number].amends + by_number[number].amended_by)
    for decision in decisions:
        if decision.number in related:
            print(f"{decision.label} {decision.date} {decision.title}")
            print(f"  {relative(decision.path)}")
            for verb, numbers in (
                ("superseded by", decision.superseded_by),
                ("changed in part by", decision.amended_by),
            ):
                if numbers:
                    print(f"  {verb} {', '.join(f'{number:04d}' for number in numbers)}")


def with_backlinks(decision: Decision) -> str:
    """The decision's text with superseded_by and amended_by set to match the others."""
    block = FRONTMATTER.match(decision.text)
    if not block:
        return decision.text
    lines, skipping = [], False
    for line in block[1].splitlines():
        if re.match(r"(superseded_by|amended_by):", line):
            skipping = True
        elif not (skipping and re.match(r"\s*-\s", line)):
            skipping = False
            lines.append(line)
    if decision.superseded_by:
        lines.append(f"superseded_by: {decision.superseded_by}")
    if decision.amended_by:
        lines.append(f"amended_by: {decision.amended_by}")
    return "---\n" + "\n".join(lines) + "\n---\n" + decision.text[block.end():]


def fix_links(text: str, old: Path, new: Path, moves: dict[Path, Path], homes: dict[str, Path]) -> str:
    """Rewrite relative links broken by a file moving from old to new, or by its targets moving."""

    def replace(match: re.Match[str]) -> str:
        link = match[2]
        if link.startswith("/") or re.match(r"[a-z][a-z0-9+.-]*:", link, re.IGNORECASE):
            return match[0]
        target = Path(os.path.normpath(old.parent / link))
        destination = moves.get(target, target)
        if target not in moves and not target.exists() and target.parent in (ADR_DIR, ARCHIVE):
            destination = homes.get(target.name, target)
        if destination == target and old.parent == new.parent:
            return match[0]
        return match[1] + Path(os.path.relpath(destination, new.parent)).as_posix() + match[3]

    return LINK.sub(replace, text)


def build_index(decisions: list[Decision], homes: dict[str, Path]) -> str:
    topics: dict[str, list[str]] = {topic: [] for topic in topic_counts(decisions)}
    entries = {}
    for decision in decisions:
        entry: dict[str, object] = {
            "title": decision.title,
            "file": homes[decision.path.name].relative_to(ADR_DIR).as_posix(),
        }
        if decision.superseded_by:
            entry["superseded_by"] = [f"{number:04d}" for number in decision.superseded_by]
        else:
            entry["paths"] = decision.paths
            if decision.proposed:
                entry["status"] = "proposed"
            for topic in decision.topics:
                topics[topic].append(decision.label)
        if decision.amended_by:
            entry["amended_by"] = [f"{number:04d}" for number in decision.amended_by]
        entries[decision.label] = entry
    # One line per topic and decision, so parallel branches rarely conflict
    topic_lines = ",\n".join(f"    {json.dumps(k)}: {json.dumps(v)}" for k, v in topics.items())
    entry_lines = ",\n".join(
        f"    {json.dumps(k)}: {json.dumps(v, ensure_ascii=False)}" for k, v in entries.items()
    )
    return f'{{\n  "topics": {{\n{topic_lines}\n  }},\n  "decisions": {{\n{entry_lines}\n  }}\n}}\n'


def plan(decisions: list[Decision]) -> tuple[dict[Path, Path], dict[Path, str]]:
    """The moves and writes that would make the folder consistent."""
    homes = {}
    for decision in decisions:
        folder = ARCHIVE if decision.superseded_by else ADR_DIR
        homes[decision.path.name] = folder / decision.path.name
    moves = {
        decision.path: homes[decision.path.name]
        for decision in decisions
        if decision.path != homes[decision.path.name]
    }
    texts = {decision.path: with_backlinks(decision) for decision in decisions}
    writes: dict[Path, str] = {}
    for name in repo_files():
        path = ROOT / name
        if path.suffix not in (".md", ".mdx") or path.is_symlink():
            continue
        try:
            current = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        new_path = moves.get(path, path)
        fixed = fix_links(texts.get(path, current), path, new_path, moves, homes)
        if fixed != current:
            writes[new_path] = fixed
    index = build_index(decisions, homes)
    if not INDEX.exists() or INDEX.read_text(encoding="utf-8") != index:
        writes[INDEX] = index
    return moves, writes


def problems(decisions: list[Decision]) -> list[str]:
    """Mistakes that sync can't fix by itself."""
    found = []
    by_number: dict[int, Decision] = {}
    names = {}
    for decision in decisions:
        if decision.number in by_number:
            found.append(
                f"{relative(decision.path)}: {decision.label} is also {by_number[decision.number].path.name}."
                " Run renumber on the newer file"
            )
        by_number.setdefault(decision.number, decision)
        names[decision.path.name] = decision.path
    for decision in decisions:
        where = relative(decision.path)
        if not decision.has_frontmatter:
            found.append(f"{where}: no frontmatter")
            continue
        if not decision.title:
            found.append(f"{where}: no # title")
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", decision.date):
            found.append(f"{where}: date must be YYYY-MM-DD")
        if not decision.topics:
            found.append(f"{where}: no topics")
        for topic in decision.topics:
            if not TOPIC.match(topic):
                found.append(f"{where}: topic {topic} must be lowercase-with-hyphens")
        if not decision.paths and not decision.superseded_by:
            found.append(f"{where}: no paths")
        for value in decision.bad_references:
            found.append(f"{where}: {value} isn't a decision number")
        for number in decision.supersedes + decision.amends:
            if number not in by_number:
                found.append(f"{where}: refers to {number:04d}, which doesn't exist")
            elif number == decision.number:
                found.append(f"{where}: can't supersede or amend itself")
        for number in set(decision.supersedes) & set(decision.amends):
            found.append(f"{where}: both supersedes and amends {number:04d}")
        if decision.superseded_by and not live(decision.number, by_number):
            found.append(f"{where}: nothing in its chain of replacements is still active")
        if decision.status not in ("", "proposed"):
            found.append(f"{where}: status can only be proposed. Leave it out once accepted")
    for path in ADR_DIR.glob("*.md"):
        if path.name not in names and path.name.lower() != "readme.md":
            found.append(f"{relative(path)}: name must look like 0001-short-name.md")
    return found


def dead_paths(decisions: list[Decision]) -> list[str]:
    files = repo_files()
    return [
        f"{relative(decision.path)}: {glob} matches no files. Point it at where the code lives now"
        for decision in decisions
        if not decision.superseded_by and not decision.proposed
        for glob in decision.paths
        if not any(map(glob_regex(glob).match, files))
    ]


def unfinished(decisions: list[Decision]) -> list[str]:
    return [
        f"{relative(decision.path)}: still has TODO sections"
        for decision in decisions
        if re.search(r"^TODO:", decision.text, re.MULTILINE)
    ]


def apply_sync() -> None:
    decisions = load()
    blocking = problems(decisions)
    if blocking:
        fail("fix these first, nothing was changed:\n  " + "\n  ".join(blocking))
    moves, writes = plan(decisions)
    for old, new in moves.items():
        new.parent.mkdir(exist_ok=True)
        old.rename(new)
        print(f"moved {relative(old)} to {relative(new)}")
    for path, text in writes.items():
        path.write_text(text, encoding="utf-8")
        print(f"updated {relative(path)}")
    if not moves and not writes:
        print("already up to date")


def sync(_: argparse.Namespace) -> None:
    apply_sync()


def check(_: argparse.Namespace) -> None:
    decisions = load()
    found = problems(decisions)
    if not found:
        moves, writes = plan(decisions)
        stale = sorted({relative(path) for path in [*moves, *writes]})
        if stale:
            found.append(f"out of date, run sync: {', '.join(stale)}")
    found += dead_paths(decisions) + unfinished(decisions)
    if found:
        print("\n".join(found))
        sys.exit(1)
    print(f"{len(decisions)} decisions, all consistent")


def next_name(decisions: list[Decision], slug: str) -> str:
    number = max((decision.number for decision in decisions), default=0) + 1
    return f"{number:04d}-{slug}.md"


def split_flag(values: list[str]) -> list[str]:
    return [part.strip() for value in values for part in value.split(",") if part.strip()]


def new(args: argparse.Namespace) -> None:
    decisions = load()
    blocking = problems(decisions)
    if blocking:
        fail("fix these first, nothing was changed:\n  " + "\n  ".join(blocking))
    by_number = {decision.number: decision for decision in decisions}
    known = {topic for decision in decisions for topic in decision.topics}
    topics, added = split_flag(args.topics), split_flag(args.new_topics)
    unknown = [topic for topic in topics if topic not in known]
    if unknown:
        fail(
            f"no topic called {', '.join(unknown)}. Use one of: {', '.join(sorted(known)) or 'none yet'}."
            " If none fits, pass it with --new-topics"
        )
    invalid = [topic for topic in added if not TOPIC.match(topic)]
    if invalid:
        fail(f"topics must be lowercase-with-hyphens: {', '.join(invalid)}")
    if not topics + added:
        fail("give at least one topic with --topics or --new-topics")
    paths = split_flag(args.paths)
    if not paths:
        fail('give at least one path with --paths. Use "**" for a rule that covers the whole repo')
    for number in args.supersedes + args.amends:
        if number not in by_number:
            fail(f"there is no decision {number}")
        if by_number[number].superseded_by:
            current = ", ".join(found.label for found in live(number, by_number))
            fail(f"{number:04d} is already superseded. Refer to {current} instead")
    both = set(args.supersedes) & set(args.amends)
    if both:
        fail(f"{', '.join(map(str, sorted(both)))}: use --supersedes or --amends, not both")
    title = " ".join(args.title.split())
    slug = re.sub(r"[^a-z0-9]+", "-", title.lower().replace("'", "")).strip("-")
    if not slug:
        fail("the title needs at least one letter or number")
    if len(slug) > 60:
        slug = slug[:61].rsplit("-", 1)[0]
    lines = [
        f"date: {datetime.date.today().isoformat()}",
        f"topics: {json.dumps(topics + added)}",
        f"paths: {json.dumps(paths)}",
    ]
    if args.supersedes:
        lines.append(f"supersedes: {args.supersedes}")
    if args.amends:
        lines.append(f"amends: {args.amends}")
    path = ADR_DIR / next_name(decisions, slug)
    path.write_text("---\n" + "\n".join(lines) + "\n---\n" + TEMPLATE.format(title=title), encoding="utf-8")
    print(f"created {relative(path)}")
    apply_sync()
    for number in args.supersedes:
        for amender in by_number[number].amended_by:
            if amender not in args.supersedes and not by_number[amender].superseded_by:
                print(f"note: {amender:04d} changed part of {number:04d} and is still active. Supersede it too if it no longer applies")
    print("Next: replace each TODO, then run check")


def renumber(args: argparse.Namespace) -> None:
    decisions = load()
    path = Path(os.path.abspath(args.file)).resolve()
    decision = next((found for found in decisions if found.path == path), None)
    if decision is None:
        fail(f"{args.file} isn't a decision in {relative(ADR_DIR)}")
    slug = re.sub(r"^(?:adr[-_]?)?\d+[-_]", "", path.stem, flags=re.IGNORECASE)
    new_path = path.with_name(next_name(decisions, slug))
    old_number, number = decision.number, number_of(new_path.name)
    for name in repo_files():
        other = ROOT / name
        if other.suffix in (".md", ".mdx") and not other.is_symlink():
            text = other.read_text(encoding="utf-8")
            fixed = fix_links(text, other, other, {path: new_path}, {})
            # The number in a link's text changes along with its target
            fixed = re.sub(
                rf"\[[^\[\]]*\](?=\([^)\s]*{re.escape(new_path.name)})",
                lambda label: re.sub(rf"\b0*{old_number}\b", f"{number:04d}", label[0]),
                fixed,
            )
            if fixed != text:
                other.write_text(fixed, encoding="utf-8")
                print(f"updated {relative(other)}")
    text = path.read_text(encoding="utf-8")
    text = re.sub(rf"^(# ADR[- ]?)0*{old_number}\b", rf"\g<1>{number:04d}", text, count=1, flags=re.MULTILINE | re.IGNORECASE)
    path.write_text(text, encoding="utf-8")
    path.rename(new_path)
    print(f"moved {relative(path)} to {relative(new_path)}")
    print(f"Next: change any mention of {old_number} that meant this decision to {number}, then run sync")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True, metavar="command")

    command = commands.add_parser("find", help="decisions that apply to a topic, file or folder")
    command.add_argument("query", nargs="+", metavar="topic|path")
    command.set_defaults(run=find)

    commands.add_parser("topics", help="every topic").set_defaults(run=list_topics)

    command = commands.add_parser("history", help="what a decision replaced and was changed by")
    command.add_argument("number", type=int)
    command.set_defaults(run=history)

    command = commands.add_parser(
        "new",
        help="record a decision",
        epilog='example: new "Rows are kept until the user deletes them" --topics database '
        '--paths "src/db/**" --amends 5',
    )
    command.add_argument("title", help="the decision itself, as a sentence")
    command.add_argument("--topics", action="append", default=[], help="existing topics, comma-separated")
    command.add_argument("--new-topics", action="append", default=[], help="topics to add, when none fits")
    command.add_argument("--paths", action="append", default=[], help='globs of the code it governs, quoted')
    command.add_argument("--supersedes", action="append", type=int, default=[], metavar="N", help="replaces all of N")
    command.add_argument("--amends", action="append", type=int, default=[], metavar="N", help="replaces part of N")
    command.set_defaults(run=new)

    commands.add_parser("sync", help="archive, fix links, rebuild index.json").set_defaults(run=sync)
    commands.add_parser("check", help="exit 1 if anything is out of date").set_defaults(run=check)

    command = commands.add_parser("renumber", help="give a file the next free number")
    command.add_argument("file")
    command.set_defaults(run=renumber)

    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
