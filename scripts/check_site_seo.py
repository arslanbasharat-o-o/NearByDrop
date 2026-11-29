#!/usr/bin/env python3
"""Check sitemap-backed site pages for basic crawl and canonical regressions."""

from datetime import date, datetime, timezone
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urljoin, urlsplit
import json
import sys
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parent.parent
SITE_PATH = "/NearByDrop/"
SITEMAP = ROOT / "docs/sitemap.xml"
TEXT_SITEMAP = ROOT / "docs/sitemap.txt"
NS = {"sm": "http://www.sitemaps.org/schemas/sitemap/0.9"}


class PageMetadata(HTMLParser):
    def __init__(self):
        super().__init__()
        self.title = []
        self.h1s = []
        self.description = ""
        self.canonical = ""
        self.robots = ""
        self.links = []
        self.ids = set()
        self.stylesheets = []
        self.capture = None
        self.structured_data = []
        self.social_titles = {}
        self.jsonld_parts = None

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if attrs.get("id"):
            self.ids.add(attrs["id"])
        if tag == "a" and attrs.get("name"):
            self.ids.add(attrs["name"])
        if tag == "title":
            self.capture = "title"
        elif tag == "h1":
            self.h1s.append([])
            self.capture = "h1"
        elif tag == "meta":
            name = attrs.get("name", "").lower()
            if name == "description":
                self.description = attrs.get("content", "").strip()
            elif name == "robots":
                self.robots = attrs.get("content", "").lower()
            key = attrs.get("property", name)
            if key in ("og:title", "twitter:title"):
                self.social_titles[key] = attrs.get("content", "").strip()
        elif tag == "script" and attrs.get("type") == "application/ld+json":
            self.jsonld_parts = []
        elif tag == "link":
            rel = attrs.get("rel", "").lower().split()
            href = attrs.get("href", "").strip()
            if "canonical" in rel:
                self.canonical = href
            if "stylesheet" in rel:
                self.stylesheets.append(href)
        elif tag == "a" and attrs.get("href"):
            self.links.append(attrs["href"])

    def handle_endtag(self, tag):
        if tag == "script" and self.jsonld_parts is not None:
            self.structured_data.append("".join(self.jsonld_parts))
            self.jsonld_parts = None
        if (tag == "title" and self.capture == "title") or (tag == "h1" and self.capture == "h1"):
            self.capture = None

    def handle_data(self, data):
        if self.jsonld_parts is not None:
            self.jsonld_parts.append(data)
        if self.capture == "title":
            self.title.append(data.strip())
        elif self.capture == "h1" and self.h1s:
            self.h1s[-1].append(data.strip())


def fail(message):
    print(f"FAIL: {message}", file=sys.stderr)
    return 1


def local_page_path(url_path):
    relative = unquote(url_path[len(SITE_PATH):])
    target = ROOT / "docs" / (relative or "index.html")
    if url_path.endswith("/"):
        target = target / "index.html" if relative else ROOT / "docs/index.html"
    target = target.resolve()
    docs = (ROOT / "docs").resolve()
    return target if target == docs or docs in target.parents else None


def structured_data_errors(blocks):
    errors = []

    def inspect(node):
        if isinstance(node, list):
            for child in node:
                inspect(child)
        elif isinstance(node, dict):
            kinds = node.get("@type", [])
            if isinstance(kinds, str):
                kinds = [kinds]
            if not isinstance(kinds, list):
                errors.append("JSON-LD @type must be a string or array")
                kinds = []
            if any(kind in ("FAQPage", "HowTo") for kind in kinds):
                errors.append("unsupported FAQ/HowTo rich-result markup on the product site")
            for child in node.values():
                inspect(child)

    for block in blocks:
        try:
            payload = json.loads(block)
            if not isinstance(payload, (dict, list)):
                errors.append("JSON-LD must contain an object or array")
            else:
                inspect(payload)
        except json.JSONDecodeError:
            errors.append("invalid JSON-LD syntax")
    return errors


def main():
    schema_sample = PageMetadata()
    schema_sample.feed('<script type="application/ld+json">{"@type":"SoftwareApplication"}</script>')
    assert not structured_data_errors(schema_sample.structured_data)
    assert structured_data_errors(['{"@type":'])
    assert structured_data_errors(['{"@graph":[{"@type":"HowTo"}]}'])
    assert structured_data_errors(['{"@type":42}'])
    assert not structured_data_errors(['{"@type":"BlogPosting","author":{"@type":"Person"}}'])
    if local_page_path(SITE_PATH) != (ROOT / "docs/index.html").resolve() or local_page_path(SITE_PATH + "../../README.md") is not None:
        return fail("site path resolution self-check failed")

    try:
        sitemap = ET.parse(SITEMAP).getroot()
    except (OSError, ET.ParseError) as exc:
        return fail(f"cannot parse {SITEMAP}: {exc}")

    urls = []
    errors = []
    today = datetime.now(timezone.utc).date()
    for entry in sitemap.findall("sm:url", NS):
        loc = (entry.findtext("sm:loc", default="", namespaces=NS) or "").strip()
        parsed = urlsplit(loc)
        if parsed.scheme != "https" or parsed.netloc != "arslanbasharat-o-o.github.io" or not parsed.path.startswith(SITE_PATH):
            errors.append(f"invalid or out-of-site sitemap URL: {loc}")
            continue
        lastmod = (entry.findtext("sm:lastmod", default="", namespaces=NS) or "").strip()
        try:
            if lastmod and date.fromisoformat(lastmod[:10]) > today:
                errors.append(f"future lastmod on {loc}: {lastmod}")
        except ValueError:
            errors.append(f"invalid lastmod on {loc}: {lastmod}")
        urls.append(loc)

    if not urls:
        errors.append("sitemap contains no valid URLs")
    if len(urls) != len(set(urls)):
        errors.append("sitemap contains duplicate URLs")
    try:
        text_urls = [line.strip() for line in TEXT_SITEMAP.read_text(encoding="utf-8").splitlines() if line.strip()]
        if text_urls != urls:
            errors.append("plain-text sitemap URLs must match the XML sitemap URLs in order")
    except OSError as exc:
        errors.append(f"cannot read {TEXT_SITEMAP}: {exc}")

    titles, descriptions, headings = set(), set(), set()
    current_version = json.loads((ROOT / "scripts/release-version.json").read_text())["version"]
    for page_url in urls:
        page_path = local_page_path(urlsplit(page_url).path)
        if page_path is None or not page_path.is_file():
            errors.append(f"sitemap URL has no published file: {page_url}")
            continue

        page = PageMetadata()
        try:
            source = page_path.read_text(encoding="utf-8")
            page.feed(source)
        except OSError as exc:
            errors.append(f"cannot read sitemap page {page_url}: {exc}")
            continue

        page_depth = len(page_path.relative_to(ROOT / "docs").parts) - 1
        expected_stylesheets = {
            urljoin(page_url, "../" * page_depth + "assets/site.css"),
            urljoin(page_url, "../" * page_depth + "assets/site-oled.css"),
        }
        if expected_stylesheets.isdisjoint({urljoin(page_url, href) for href in page.stylesheets}):
            errors.append(f"missing local site stylesheet: {page_path.relative_to(ROOT)}")
        if "cdn.tailwindcss.com" in source:
            errors.append(f"Tailwind Play CDN must not be used in production: {page_path.relative_to(ROOT)}")

        title = " ".join(" ".join(page.title).split())
        h1s = [" ".join(" ".join(h1).split()) for h1 in page.h1s]
        relative_path = page_path.relative_to(ROOT)
        for error in structured_data_errors(page.structured_data):
            errors.append(f"{error}: {relative_path}")
        if page_path == ROOT / "docs/index.html":
            for key in ("og:title", "twitter:title"):
                if page.social_titles.get(key) != title:
                    errors.append(f"homepage {key} must agree with its search title")
        if not title:
            errors.append(f"missing title: {relative_path}")
        elif title in titles:
            errors.append(f"duplicate title: {title}")
        titles.add(title)
        if not page.description:
            errors.append(f"missing meta description: {relative_path}")
        elif page.description in descriptions:
            errors.append(f"duplicate meta description: {page.description}")
        descriptions.add(page.description)
        if page.canonical != page_url:
            errors.append(f"canonical mismatch in {relative_path}: {page.canonical!r}")
        if "noindex" in page.robots:
            errors.append(f"noindex page is listed in sitemap: {relative_path}")
        if len(h1s) != 1 or not h1s[0]:
            errors.append(f"expected one non-empty H1 in {relative_path}")
        elif h1s[0] in headings:
            errors.append(f"duplicate H1: {h1s[0]}")
        if h1s:
            headings.add(h1s[0])

        for href in page.links:
            target = urlsplit(urljoin(page_url, href))
            if (target.netloc == "github.com"
                and target.path.startswith("/arslanbasharat-o-o/NearByDrop/releases/download/")
                and not target.path.startswith(f"/arslanbasharat-o-o/NearByDrop/releases/download/v{current_version}/")):
                errors.append(f"stale release download in {relative_path}: {href}")
            if target.netloc != "arslanbasharat-o-o.github.io":
                continue
            if not target.path.startswith(SITE_PATH):
                errors.append(f"same-host link escapes project root in {relative_path}: {href}")
                continue
            if target.path.endswith("/index.html"):
                errors.append(f"internal link uses index.html alias: {relative_path} -> {href}")
            target_path = local_page_path(target.path)
            if target_path is None or not target_path.is_file():
                errors.append(f"broken internal link in {relative_path}: {href}")
            elif target.fragment:
                fragment_page = PageMetadata()
                fragment_page.feed(target_path.read_text(encoding="utf-8"))
                if unquote(target.fragment) not in fragment_page.ids:
                    errors.append(f"broken internal fragment in {relative_path}: {href}")

    if errors:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        return 1
    print(f"SEO checks passed: {len(urls)} sitemap URLs, unique titles, canonicals, metadata, and internal links.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
