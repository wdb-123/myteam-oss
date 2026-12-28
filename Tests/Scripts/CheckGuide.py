"""Check links that must work both on the site and in the offline app bundle."""
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit

site = Path(__file__).resolve().parents[2] / "website"


class Page(HTMLParser):
    def __init__(self, name):
        super().__init__()
        self.ids = set()
        self.links = []
        self.html = (site / name).read_text(encoding="utf-8")
        self.feed(self.html)
        self.close()

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if "id" in attrs:
            assert attrs["id"] not in self.ids, attrs["id"]
            self.ids.add(attrs["id"])
        for key in ("href", "src"):
            if key in attrs:
                self.links.append(urlsplit(attrs[key]))


guide = Page("guide.html")
home = Page("index.html")
assert {"install", "first", "models", "papers", "phone", "remote", "backup", "help"} <= guide.ids
assert any(link.path == "guide.html" for link in home.links)
for link in guide.links:
    assert link.scheme == "https" or (not link.netloc and not link.path and link.fragment in guide.ids), link
for link in home.links:
    if link.path == "guide.html" and link.fragment:
        assert link.fragment in guide.ids, link
assert "上线前补充" not in Page("privacy.html").html
print("PASS: guide chapters, offline links, homepage and privacy")
