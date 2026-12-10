#!/usr/bin/env python3
"""Look Up helper: finds dictionary, thesaurus, and Wikipedia data for one word or phrase.

Usage:
    look_up.py lookup TERM --id N --sources wordnet,wiktionary,thesaurus,wikipedia
                           [--wiki-lang en] [--cache DIR] [--offline] [--brief]

Prints one JSON object per line, one per requested source, in the order the sources
finish, then {"id": N, "done": true}. Every object carries "id" (echoed so the caller can
drop answers to an older lookup) and "source". A source that worked has "ok": true and
"found": true/false; one that failed has "ok": false, "error" (a short code), and
"message".

Sources:
    wordnet     Local WordNet 3.0 through the `wn` command. Works offline.
    wiktionary  English Wiktionary: definitions from the REST definition endpoint, plus
                pronunciation, audio, hyphenation, and etymology from the parsed English
                section of the page. --brief skips the parsed section.
    thesaurus   Synonyms and antonyms grouped by sense: from WordNet when `wn` is
                installed, otherwise from Wiktionary's synonym and antonym lists.
    wikipedia   The Wikipedia REST page summary; its thumbnail is saved into --cache.

Only JSON and image or audio data is downloaded; nothing fetched is ever executed. Uses
the standard library only.
"""

import argparse
import hashlib
import html
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from html.parser import HTMLParser

USER_AGENT = "noctalia-look-up/0.1 (https://github.com/noctalia-dev/community-plugins)"
TIMEOUT_S = 6
# The panel stops the helper after 20 s; answer before that, even when every request is slow.
DEADLINE = time.monotonic() + 16
MAX_TERM_CHARS = 100

# Limits that keep the JSON small enough for the panel to render in one callback.
MAX_SENSES_PER_POS = 30
MAX_SUBSENSES = 6
MAX_EXAMPLES = 2
MAX_THESAURUS_GROUPS = 10
MAX_SYNONYMS = 14
MAX_ANTONYMS = 6
MAX_ORIGIN_CHARS = 700
CACHE_MAX_FILES = 60
CACHE_MAX_AGE_S = 7 * 24 * 3600

WN_POS = {"noun": "noun", "verb": "verb", "adj": "adjective", "adv": "adverb"}
WN_POS_FLAG = {"noun": "n", "verb": "v", "adj": "a", "adv": "r"}

WIKTIONARY_POS = {
    "noun", "proper noun", "verb", "adjective", "adverb", "pronoun", "preposition",
    "conjunction", "interjection", "determiner", "article", "numeral", "particle",
    "phrase", "prepositional phrase", "proverb", "prefix", "suffix", "idiom",
    "contraction", "abbreviation", "initialism", "acronym", "symbol", "letter",
}

_print_lock = threading.Lock()


def emit(obj):
    line = json.dumps(obj, ensure_ascii=False, separators=(",", ":"))
    with _print_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def clean_space(text):
    return re.sub(r"\s+", " ", text).strip()


def clip(text, limit):
    if len(text) <= limit:
        return text
    cut = text[:limit]
    stop = cut.rfind(". ")
    if stop > limit // 2:
        return cut[: stop + 1]
    return cut.rstrip() + "…"


# ── HTTP ─────────────────────────────────────────────────────────────────────


class NotFound(Exception):
    pass


class SourceError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


def http_get(url, accept="application/json"):
    remaining = DEADLINE - time.monotonic()
    if remaining < 1:
        raise SourceError("timeout", "out of time")
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": accept})
    try:
        with urllib.request.urlopen(request, timeout=min(TIMEOUT_S, remaining)) as response:
            return response.read()
    except urllib.error.HTTPError as err:
        if err.code == 404:
            raise NotFound() from err
        raise SourceError("http", f"HTTP {err.code}") from err
    except TimeoutError as err:
        raise SourceError("timeout", "timed out") from err
    except (urllib.error.URLError, OSError) as err:
        reason = getattr(err, "reason", err)
        if isinstance(reason, TimeoutError):
            raise SourceError("timeout", "timed out") from err
        raise SourceError("network", str(reason)) from err


def http_json(url):
    try:
        return json.loads(http_get(url))
    except ValueError as err:
        raise SourceError("http", "unreadable response") from err


def download(url, dest):
    if os.path.exists(dest):
        return True
    tmp = dest + ".part"
    try:
        data = http_get(url, accept="image/*")
        with open(tmp, "wb") as handle:
            handle.write(data)
        os.replace(tmp, dest)
        return True
    except (NotFound, SourceError, OSError):
        try:
            os.remove(tmp)
        except OSError:
            pass
        return False


def prune_cache(cache_dir):
    try:
        entries = []
        now = time.time()
        for name in os.listdir(cache_dir):
            path = os.path.join(cache_dir, name)
            if not os.path.isfile(path):
                continue
            mtime = os.path.getmtime(path)
            if now - mtime > CACHE_MAX_AGE_S:
                os.remove(path)
            else:
                entries.append((mtime, path))
        entries.sort(reverse=True)
        for _, path in entries[CACHE_MAX_FILES:]:
            os.remove(path)
    except OSError:
        pass


# ── A small HTML tree ────────────────────────────────────────────────────────

VOID_TAGS = {
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
    "param", "source", "track", "wbr",
}
SKIP_TEXT_TAGS = {"style", "script", "sup"}


class Node:
    __slots__ = ("tag", "attrs", "children", "parent")

    def __init__(self, tag, attrs, parent):
        self.tag = tag
        self.attrs = attrs
        self.children = []
        self.parent = parent

    def classes(self):
        return self.attrs.get("class", "").split()

    def has_class(self, name):
        return name in self.classes()

    def elements(self):
        return [child for child in self.children if isinstance(child, Node)]

    def walk(self):
        stack = [self]
        while stack:
            node = stack.pop()
            yield node
            stack.extend(reversed(node.elements()))

    def find_all(self, predicate):
        return [node for node in self.walk() if predicate(node)]

    def find(self, predicate):
        for node in self.walk():
            if predicate(node):
                return node
        return None

    def text(self, skip=lambda node: False):
        parts = []
        self._collect(parts, skip)
        return clean_space(html.unescape("".join(parts)))

    def _collect(self, parts, skip):
        for child in self.children:
            if isinstance(child, str):
                parts.append(child)
            elif child.tag in SKIP_TEXT_TAGS or child.has_class("mw-editsection") or child.has_class("error") or skip(child):
                continue
            else:
                if child.tag in ("br", "li", "p", "div", "dd"):
                    parts.append(" ")
                child._collect(parts, skip)


class TreeBuilder(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = Node("root", {}, None)
        self.stack = [self.root]

    def handle_starttag(self, tag, attrs):
        node = Node(tag, {k: (v or "") for k, v in attrs}, self.stack[-1])
        self.stack[-1].children.append(node)
        if tag not in VOID_TAGS:
            self.stack.append(node)

    def handle_startendtag(self, tag, attrs):
        node = Node(tag, {k: (v or "") for k, v in attrs}, self.stack[-1])
        self.stack[-1].children.append(node)

    def handle_endtag(self, tag):
        for i in range(len(self.stack) - 1, 0, -1):
            if self.stack[i].tag == tag:
                del self.stack[i:]
                return

    def handle_data(self, data):
        self.stack[-1].children.append(data)


def parse_html(source):
    builder = TreeBuilder()
    builder.feed(source)
    builder.close()
    return builder.root


# ── WordNet ──────────────────────────────────────────────────────────────────

RE_WN_HEADER = re.compile(r"^(Overview|Similarity|Antonyms) of (noun|verb|adj|adv) (.+)$")
RE_WN_SENSE_LINE = re.compile(r"^(\d+)\. (?:\(\d+\) )?(.+?) -- \((.*)\)$")
RE_WN_SENSE = re.compile(r"^Sense (\d+)$")
RE_WN_MARKER = re.compile(r"\((?:a|p|ip|predicate|prenominal|postnominal)\)|\(vs\. [^)]*\)")


def wn_run(term, *flags):
    if term.startswith("-"):
        return ""  # wn would read it as an option
    try:
        result = subprocess.run(
            ["wn", term, *flags], capture_output=True, text=True, timeout=TIMEOUT_S, check=False
        )
    except (OSError, subprocess.SubprocessError) as err:
        raise SourceError("wordnet", str(err)) from err
    return result.stdout


def wn_words(text):
    words = []
    for word in text.split(","):
        word = clean_space(RE_WN_MARKER.sub("", word)).replace("_", " ")
        if word and word not in words:
            words.append(word)
    return words


def wn_split_gloss(gloss):
    """'definition; "ex 1"; "ex 2"' -> ('definition', ['ex 1', 'ex 2'])."""
    first_quote = gloss.find('"')
    if first_quote < 0:
        return gloss.strip(" ;"), []
    definition = gloss[:first_quote].strip(" ;")
    examples = [clean_space(x) for x in re.findall(r'"([^"]*)"', gloss[first_quote:])]
    return definition, [x for x in examples if x]


def wordnet_overview(term):
    """Returns [{pos, lemma, senses: [{n, words, text, examples}]}] in wn's order."""
    groups = []
    current = None
    for raw in wn_run(term, "-over").splitlines():
        line = raw.strip()
        header = RE_WN_HEADER.match(line)
        if header and header.group(1) == "Overview":
            current = {"pos": header.group(2), "lemma": header.group(3).replace("_", " "), "senses": []}
            groups.append(current)
            continue
        sense = RE_WN_SENSE_LINE.match(line)
        if sense and current is not None:
            definition, examples = wn_split_gloss(sense.group(3))
            current["senses"].append({
                "n": int(sense.group(1)),
                "words": wn_words(sense.group(2)),
                "text": definition,
                "examples": examples[:MAX_EXAMPLES],
            })
    return [group for group in groups if group["senses"]]


def wordnet_relations(term, flags):
    """Parses -synsa / -ants* output into {(pos, lemma, sense): {"similar": [], "antonyms": []}}."""
    relations = {}
    output = wn_run(term, *flags)
    pos = lemma = None
    key = None
    first_line = False
    for raw in output.splitlines():
        line = raw.strip()
        header = RE_WN_HEADER.match(line)
        if header:
            pos, lemma, key = header.group(2), header.group(3).replace("_", " "), None
            continue
        sense = RE_WN_SENSE.match(line)
        if sense and pos is not None:
            key = (pos, lemma, int(sense.group(1)))
            relations[key] = {"similar": [], "antonyms": []}
            first_line = True
            continue
        if key is None or not line:
            if not line:
                first_line = False
            continue
        entry = relations[key]
        if first_line:
            first_line = False
            for antonym in re.findall(r"\(vs\. ([^)]*)\)", line):
                entry["antonyms"].extend(wn_words(antonym))
            continue
        if line.startswith("=>"):
            words = wn_words(line[2:])
            if entry.get("_mode") == "antonym":
                entry["antonyms"].extend(words)
            else:
                entry["similar"].extend(words)
        elif line.startswith("Antonym of"):
            entry["_mode"] = "antonym"
        elif line.startswith("INDIRECT") or line.startswith("Also See"):
            key = None
    for entry in relations.values():
        entry.pop("_mode", None)
    return relations


def wordnet_dictionary(term):
    groups = wordnet_overview(term)
    if not groups:
        return {"found": False}
    out = []
    for group in groups:
        out.append({
            "pos": WN_POS[group["pos"]],
            "lemma": group["lemma"],
            "senses": [
                {"text": s["text"], "examples": s["examples"]}
                for s in group["senses"][:MAX_SENSES_PER_POS]
                if s["text"]
            ],
        })
    return {
        "found": True,
        "label": "WordNet 3.0",
        "headword": groups[0]["lemma"],
        "groups": out,
    }


def wordnet_thesaurus(term):
    groups = wordnet_overview(term)
    if not groups:
        return {"found": False}
    flags = []
    for group in groups:
        pos = group["pos"]
        flag = "-synsa" if pos == "adj" else f"-ants{WN_POS_FLAG[pos]}"
        if flag not in flags:
            flags.append(flag)
    relations = wordnet_relations(term, flags) if flags else {}
    out = []
    for group in groups:
        lemma_lower = group["lemma"].lower()
        for sense in group["senses"]:
            related = relations.get((group["pos"], group["lemma"], sense["n"]), {})
            synonyms = [w for w in sense["words"] if w.lower() != lemma_lower and w.lower() != term.lower()]
            for word in related.get("similar", []):
                if word.lower() != lemma_lower and word not in synonyms:
                    synonyms.append(word)
            antonyms = []
            for word in related.get("antonyms", []):
                if word not in antonyms:
                    antonyms.append(word)
            if not synonyms and not antonyms:
                continue
            out.append({
                "pos": WN_POS[group["pos"]],
                "sense": sense["text"],
                "synonyms": synonyms[:MAX_SYNONYMS],
                "antonyms": antonyms[:MAX_ANTONYMS],
            })
            if len(out) >= MAX_THESAURUS_GROUPS:
                break
        if len(out) >= MAX_THESAURUS_GROUPS:
            break
    return {"found": bool(out), "label": "WordNet 3.0", "groups": out}


# ── Wiktionary ───────────────────────────────────────────────────────────────

WIKTIONARY = "https://en.wiktionary.org"


def title_candidates(term):
    candidates = []
    for title in (term, term.lower(), term[:1].upper() + term[1:].lower(), term.title()):
        if title and title not in candidates:
            candidates.append(title)
    return candidates


def page_path(title):
    return urllib.parse.quote(title.replace(" ", "_"), safe="")


def definition_parts(fragment):
    """Splits one REST definition into its own text and its nested sub-senses."""
    root = parse_html(fragment)
    nested = lambda node: node.tag in ("ol", "ul", "dl")
    text = root.text(skip=nested)
    subsenses = []
    for ol in root.find_all(lambda node: node.tag == "ol"):
        for li in ol.elements():
            if li.tag == "li":
                sub = li.text(skip=nested)
                if sub:
                    subsenses.append({"text": sub})
        break
    return text, subsenses[:MAX_SUBSENSES]


def wiktionary_entry(title):
    """[{pos, senses}] for the English entry on one page; [] when there is none."""
    try:
        data = http_json(f"{WIKTIONARY}/api/rest_v1/page/definition/{page_path(title)}?redirect=true")
    except NotFound:
        return []
    entries = data.get("en") if isinstance(data, dict) else None
    groups = []
    for entry in entries or []:
        senses = []
        for definition in entry.get("definitions", []):
            text, subsenses = definition_parts(definition.get("definition", ""))
            if not text and not subsenses:
                continue
            examples = []
            for example in definition.get("examples", []) or []:
                example_text = parse_html(example).text()
                if example_text:
                    examples.append(example_text)
            senses.append({"text": text, "examples": examples[:MAX_EXAMPLES], "subsenses": subsenses})
            if len(senses) >= MAX_SENSES_PER_POS:
                break
        pos = entry.get("partOfSpeech", "").lower()
        if not senses:
            continue
        if groups and groups[-1]["pos"] == pos:
            # One part of speech under several etymologies, as on "Paris".
            groups[-1]["senses"] = (groups[-1]["senses"] + senses)[:MAX_SENSES_PER_POS]
        else:
            groups.append({"pos": pos, "senses": senses})
    return groups


def sense_count(groups):
    return sum(len(group["senses"]) for group in groups)


def wiktionary_definitions(term):
    """(title, groups) for the best page for term, or (None, [])."""
    # A capitalised word is often just the start of a sentence ("Dog"), but can be a name
    # ("Paris") or an adjective ("Polish"); look at both pages, lead with the fuller entry,
    # and list the other page's senses after it, labelled with its spelling.
    if is_capitalised_word(term):
        pages = [(term.lower(), wiktionary_entry(term.lower())), (term, wiktionary_entry(term))]
        pages = [page for page in pages if page[1]]
        if pages:
            pages.sort(key=lambda page: -sense_count(page[1]))  # stable: lowercase wins ties
            title, groups = pages[0]
            for other, other_groups in pages[1:]:
                groups = groups + [dict(group, pos=f"{group['pos']} · {other}") for group in other_groups]
            return title, groups
    for title in title_candidates(term):
        groups = wiktionary_entry(title)
        if groups:
            return title, groups
    return None, []


def english_section(title):
    """[(level, heading, nodes)] for the English part of a Wiktionary page, or None.

    Asks for the whole rendered page with default options: that is served from the
    parser cache in about a second, while rendering a single section, or passing any
    rendering option, takes several seconds every time.
    """
    query = (
        f"{WIKTIONARY}/w/api.php?action=parse&format=json&formatversion=2&redirects=1"
        f"&prop=text&page={page_path(title)}"
    )
    data = http_json(query)
    if not isinstance(data, dict):
        raise SourceError("http", "Wiktionary returned an unexpected response")
    error = data.get("error")
    if error is not None:
        if error.get("code") == "missingtitle":
            return None
        raise SourceError("http", f"Wiktionary: {error.get('info') or error.get('code') or 'error'}")
    parse = data.get("parse")
    text = parse.get("text") if isinstance(parse, dict) else None
    if not isinstance(text, str) or not text:
        raise SourceError("http", "Wiktionary returned no page text")
    english = None
    for level, heading, nodes in heading_sections(parse_html(text)):
        if level == 2:
            if english is not None:
                break
            if heading == "English":
                english = []
            continue
        if english is not None:
            english.append((level, heading, nodes))
    return english


def heading_sections(root):
    """Flattens the page into [(level, title, [nodes])] following each heading."""
    container = root.find(lambda node: node.has_class("mw-parser-output")) or root
    sections = []
    current = (1, "", [])
    for node in container.elements():
        heading = None
        if node.has_class("mw-heading"):
            heading = node.find(lambda n: n.tag in ("h2", "h3", "h4", "h5", "h6"))
        elif node.tag in ("h2", "h3", "h4", "h5", "h6"):
            heading = node
        if heading is not None:
            sections.append(current)
            current = (int(heading.tag[1]), heading.text(), [])
        else:
            current[2].append(node)
    sections.append(current)
    return sections


ACCENTS = {
    "uk": "UK",
    "rp": "UK",
    "received pronunciation": "UK",
    "british english": "UK",
    "us": "US",
    "ga": "US",
    "general american": "US",
    "canada": "CA",
    "standard canadian": "CA",
    "australia": "AU",
    "general australian": "AU",
    "new zealand": "NZ",
}


def accent_label(li):
    """['UK'], ['US', 'CA'], … from the accent qualifier at the start of a pronunciation line."""
    nested = lambda n: n.tag in ("ul", "ol", "table")
    accent = None
    for node in li.elements():
        if nested(node):
            continue
        accent = node.find(lambda n: n.has_class("usage-label-accent"))
        if accent is not None:
            break
    if accent is None:
        return []
    labels = []
    for part in accent.text().split(","):
        part = part.strip()
        short = ACCENTS.get(part.lower(), part if 0 < len(part) <= 14 else "")
        if short and short not in labels:
            labels.append(short)
    return labels


def original_audio_url(src):
    """//upload…/transcoded/5/5f/X.ogg/X.ogg.mp3 -> https://upload…/5/5f/X.ogg (the upload itself)."""
    url = "https:" + src if src.startswith("//") else src
    if "/transcoded/" in url:
        head, tail = url.split("/transcoded/", 1)
        parts = tail.split("/")
        if len(parts) >= 4:
            url = head + "/" + "/".join(parts[:3])
    return url


def pronunciation_info(nodes):
    info = {"pronunciations": [], "syllables": None, "audio": None}
    entries = []  # [label set, ipa] in page order, merged by IPA
    audios = []
    for node in nodes:
        if node.tag != "ul":
            continue
        for li in node.elements():
            if li.tag != "li":
                continue
            own_text = li.text(skip=lambda n: n.tag in ("ul", "ol"))
            if own_text.startswith("Hyphenation") and info["syllables"] is None:
                word = li.find(lambda n: n.attrs.get("lang") == "en")
                if word is not None:
                    info["syllables"] = word.text().replace("‧", "·")
                continue
            ipa = None
            for child in li.elements():
                if child.tag in ("ul", "ol"):
                    continue
                ipa = child.find(lambda n: n.tag == "span" and n.has_class("IPA") and n.text().startswith("/"))
                if ipa is not None:
                    break
            if ipa is not None:
                value, labels = ipa.text(), accent_label(li)
                for entry in entries:
                    if entry[1] == value:
                        entry[0].extend(label for label in labels if label not in entry[0])
                        break
                else:
                    entries.append([labels, value])
        for audio in node.find_all(lambda n: n.tag == "audio"):
            source = audio.find(lambda n: n.tag == "source" and n.attrs.get("src"))
            if source is not None:
                audios.append((audio.attrs.get("data-mwtitle", "").lower(), source.attrs["src"]))
    # UK and US first, like a learner's dictionary; at most two lines.
    entries.sort(key=lambda e: 0 if any(label in ("UK", "US") for label in e[0]) else 1)
    info["pronunciations"] = [{"label": ", ".join(e[0][:2]), "ipa": e[1]} for e in entries[:2]]
    if audios:
        audios.sort(key=lambda a: 0 if "en-us" in a[0] else 1 if "en-uk" in a[0] else 2)
        url = original_audio_url(audios[0][1])
        name = re.sub(r"[^A-Za-z0-9._-]", "_", url.rsplit("/", 1)[-1])[:80]
        info["audio"] = {"url": url, "file": name}
    return info


def nyms(node, kind):
    """Words from a {{syn}}/{{ant}} line: <span class="nyms synonym">Synonyms: <a>…</a>; …</span>."""
    words = []
    for span in node.find_all(lambda n: n.has_class("nyms") and n.has_class(kind)):
        for link in span.find_all(lambda n: n.tag == "a"):
            href = link.attrs.get("href", "")
            if not href.startswith("/wiki/") or href.startswith("/wiki/Thesaurus:") or ":" in href[6:].split("#")[0]:
                continue
            word = link.text()
            if word and word not in words:
                words.append(word)
    return words


def short_gloss(text):
    text = clean_space(re.sub(r"\([^)]*\)", "", text))
    return clip(re.sub(r" ([.,;:])", r"\1", text), 90)


def thesaurus_from_section(sections):
    groups = []
    pos = None
    for level, heading, nodes in sections:
        name = heading.lower()
        if name in WIKTIONARY_POS:
            pos = name
            for node in nodes:
                if node.tag != "ol":
                    continue
                for li in node.elements():
                    if li.tag != "li":
                        continue
                    synonyms = nyms(li, "synonym")
                    antonyms = nyms(li, "antonym")
                    if synonyms or antonyms:
                        gloss = li.text(skip=lambda n: n.tag in ("ol", "ul", "dl"))
                        groups.append({
                            "pos": pos,
                            "sense": short_gloss(gloss),
                            "synonyms": synonyms[:MAX_SYNONYMS],
                            "antonyms": antonyms[:MAX_ANTONYMS],
                        })
        elif name in ("synonyms", "antonyms") and pos is not None:
            for node in nodes:
                for li in node.find_all(lambda n: n.tag == "li"):
                    qualifier = li.find(lambda n: n.has_class("ib-content") or n.has_class("qualifier-content"))
                    words = []
                    for link in li.find_all(lambda n: n.tag == "a"):
                        href = link.attrs.get("href", "")
                        if href.startswith("/wiki/") and ":" not in href[6:].split("#")[0]:
                            word = link.text()
                            if word and word not in words:
                                words.append(word)
                    if not words:
                        continue
                    groups.append({
                        "pos": pos,
                        "sense": short_gloss(qualifier.text()) if qualifier is not None else "",
                        "synonyms": words[:MAX_SYNONYMS] if name == "synonyms" else [],
                        "antonyms": words[:MAX_ANTONYMS] if name == "antonyms" else [],
                    })
        if len(groups) >= MAX_THESAURUS_GROUPS:
            break
    return groups[:MAX_THESAURUS_GROUPS]


def origin_paragraphs(sections):
    origins = []
    for level, heading, nodes in sections:
        if not heading.startswith("Etymology"):
            continue
        paragraphs = [
            node for node in nodes
            if node.tag == "p" and node.find(lambda n: n.has_class("error")) is None
        ]
        text = " ".join(node.text() for node in paragraphs)
        text = clean_space(text)
        if text and not text.startswith("Lua error"):
            origins.append(clip(text, MAX_ORIGIN_CHARS))
        if len(origins) >= 2:
            break
    return origins


def is_capitalised_word(term):
    return " " not in term and term[:1].isupper() and term[1:].islower()


class WiktionaryPage:
    """Fetches a page once; both the dictionary and the thesaurus read it."""

    def __init__(self, term, brief):
        self.term = term
        self.brief = brief
        self.title = None
        self.groups = []
        self.sections = []
        self.error = None  # the definitions failed
        self.section_error = None  # only pronunciation, origin, and synonyms failed

    def load(self):
        # Rendering the page is the slow request (about a second), so it starts at once for
        # the likely titles, while the definitions are fetched.
        guesses = [self.term.lower(), self.term] if is_capitalised_word(self.term) else [self.term]
        prefetched = {}

        def prefetch(title):
            try:
                prefetched[title] = english_section(title)
            except SourceError as err:
                prefetched[title] = err

        threads = []
        if not self.brief:
            for title in guesses:
                thread = threading.Thread(target=prefetch, args=(title,), daemon=True)
                thread.start()
                threads.append(thread)
        try:
            self.title, self.groups = wiktionary_definitions(self.term)
        except SourceError as err:
            self.error = err
        for thread in threads:
            thread.join()
        if self.error is not None or self.title is None or self.brief:
            return self
        try:
            sections = prefetched[self.title] if self.title in prefetched else english_section(self.title)
            if isinstance(sections, SourceError):
                raise sections
            self.sections = sections or []
        except SourceError as err:
            self.section_error = err
        return self


def wiktionary_result(page):
    if page.error is not None:
        raise page.error
    if page.title is None:
        return {"found": False}
    result = {
        "found": True,
        "label": "Wiktionary",
        "headword": page.title,
        "url": f"{WIKTIONARY}/wiki/{page_path(page.title)}#English",
        "groups": page.groups,
        "origin": [],
        "pronunciations": [],
    }
    if page.section_error is not None:
        # The definitions came through, but pronunciation and origin did not.
        result["partial"] = page.section_error.code
    if page.sections:
        for level, heading, nodes in page.sections:
            if heading.startswith("Pronunciation"):
                result.update(pronunciation_info(nodes))
                break
        result["origin"] = origin_paragraphs(page.sections)
    return result


def wiktionary_thesaurus(page):
    if page.error is not None:
        raise page.error
    if page.section_error is not None:
        raise page.section_error
    if page.title is None or not page.sections:
        return {"found": False}
    groups = thesaurus_from_section(page.sections)
    return {"found": bool(groups), "label": "Wiktionary", "groups": groups}


# ── Wikipedia ────────────────────────────────────────────────────────────────


def wikipedia_result(term, lang, cache_dir):
    base = f"https://{lang}.wikipedia.org/api/rest_v1/page/summary/"
    data = None
    for title in (term, term.title()):
        try:
            data = http_json(base + page_path(title) + "?redirect=true")
            break
        except NotFound:
            continue
    if not data or data.get("type") == "no-extract" and not data.get("extract"):
        return {"found": False}
    result = {
        "found": True,
        "label": "Wikipedia",
        "title": data.get("title") or term,
        "description": data.get("description") or "",
        "extract": clean_space(data.get("extract") or ""),
        "disambiguation": data.get("type") == "disambiguation",
        "url": ((data.get("content_urls") or {}).get("desktop") or {}).get("page")
        or f"https://{lang}.wikipedia.org/wiki/{page_path(term)}",
    }
    thumbnail = (data.get("thumbnail") or {}).get("source")
    if thumbnail and cache_dir:
        path_part = urllib.parse.urlparse(thumbnail).path
        ext = os.path.splitext(path_part)[1].lower()
        if ext not in (".jpg", ".jpeg", ".png", ".webp", ".gif"):
            ext = ".img"
        name = "wiki-" + hashlib.sha1(thumbnail.encode()).hexdigest()[:16] + ext
        dest = os.path.join(cache_dir, name)
        if download(thumbnail, dest):
            result["thumbnail"] = dest
    return result


# ── Main ─────────────────────────────────────────────────────────────────────


def run_source(lookup_id, source, fn):
    try:
        payload = fn()
        payload.update({"id": lookup_id, "source": source, "ok": True})
    except SourceError as err:
        payload = {"id": lookup_id, "source": source, "ok": False, "error": err.code, "message": err.message}
    except Exception as err:  # A parser surprise must not hide the other sources.
        payload = {"id": lookup_id, "source": source, "ok": False, "error": "internal", "message": str(err)}
    emit(payload)


def main():
    parser = argparse.ArgumentParser(description="Look Up helper")
    sub = parser.add_subparsers(dest="command", required=True)
    lookup = sub.add_parser("lookup")
    lookup.add_argument("term")
    lookup.add_argument("--id", type=int, default=0)
    lookup.add_argument("--sources", default="wordnet,wiktionary,thesaurus,wikipedia")
    lookup.add_argument("--wiki-lang", default="en")
    lookup.add_argument("--cache", default="")
    lookup.add_argument("--offline", action="store_true")
    lookup.add_argument("--brief", action="store_true")
    args = parser.parse_args()

    term = clean_space(args.term)[:MAX_TERM_CHARS]
    sources = [s for s in args.sources.split(",") if s]
    lang = args.wiki_lang if re.fullmatch(r"[a-z][a-z-]{1,15}", args.wiki_lang or "") else "en"
    lookup_id = args.id
    if not term:
        emit({"id": lookup_id, "done": True})
        return

    if args.cache:
        try:
            os.makedirs(args.cache, mode=0o700, exist_ok=True)
            prune_cache(args.cache)
        except OSError:
            args.cache = ""

    has_wordnet = shutil.which("wn") is not None

    def offline():
        raise SourceError("offline", "offline mode")

    def missing_wordnet():
        raise SourceError("missing", "wn is not installed")

    threads = []

    def start(fn):
        thread = threading.Thread(target=fn, daemon=True)
        thread.start()
        threads.append(thread)

    # Local sources answer first, from this thread.
    if "wordnet" in sources:
        run_source(lookup_id, "wordnet", (lambda: wordnet_dictionary(term)) if has_wordnet else missing_wordnet)
    thesaurus_online = "thesaurus" in sources and not has_wordnet
    if "thesaurus" in sources and has_wordnet:
        run_source(lookup_id, "thesaurus", lambda: wordnet_thesaurus(term))

    if "wiktionary" in sources or thesaurus_online:
        def wiktionary_job():
            if args.offline:
                if "wiktionary" in sources:
                    run_source(lookup_id, "wiktionary", offline)
                if thesaurus_online:
                    run_source(lookup_id, "thesaurus", offline)
                return
            page = WiktionaryPage(term, args.brief).load()
            if "wiktionary" in sources:
                run_source(lookup_id, "wiktionary", lambda: wiktionary_result(page))
            if thesaurus_online:
                run_source(lookup_id, "thesaurus", lambda: wiktionary_thesaurus(page))

        start(wiktionary_job)

    if "wikipedia" in sources:
        start(lambda: run_source(
            lookup_id, "wikipedia", offline if args.offline else (lambda: wikipedia_result(term, lang, args.cache))
        ))

    for thread in threads:
        thread.join()
    emit({"id": lookup_id, "done": True})


if __name__ == "__main__":
    main()
