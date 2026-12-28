"""Check links that must work both on the site and in the offline app bundle."""
from html.parser import HTMLParser
from pathlib import Path
import plistlib
from urllib.parse import urlsplit

site = Path(__file__).resolve().parents[2] / "website"


class Page(HTMLParser):
    def __init__(self, name):
        super().__init__()
        self.ids = set()
        self.images = set()
        self.links = []
        self.html = (site / name).read_text(encoding="utf-8")
        self.feed(self.html)
        self.close()

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "img" and attrs.get("src", "").startswith("guide-assets/"):
            assert attrs.get("alt")
            self.images.add(attrs["src"])
        if "id" in attrs:
            assert attrs["id"] not in self.ids, attrs["id"]
            self.ids.add(attrs["id"])
        for key in ("href", "src"):
            if key in attrs:
                self.links.append(urlsplit(attrs[key]))


guide = Page("guide.html")
home = Page("index.html")
assert {"downloads", "cage", "memory", "install", "first", "models", "papers", "phone", "remote", "backup", "help"} <= guide.ids
assert any(link.path == "guide.html" for link in home.links)
assets = {str(path.relative_to(site)) for path in (site / "guide-assets").iterdir()
          if path.is_file() and not path.is_symlink()}
assert guide.images | {"guide-assets/Cage-LICENSE.txt"} == assets
assert len(guide.images) >= 10
for name in guide.images:
    signature = {".jpg": b"\xff\xd8\xff", ".png": b"\x89PNG\r\n\x1a\n"}[Path(name).suffix]
    assert (site / name).read_bytes().startswith(signature), name
for link in guide.links:
    if link.scheme == "https" and link.netloc:
        continue
    assert not link.scheme and not link.netloc and not link.query, link
    assert link.path in assets | {"agent.txt"} or (not link.path and link.fragment in guide.ids), link
checklist = (site / "agent.txt").read_text(encoding="utf-8")
version = plistlib.loads((site.parent / "Support/Info.plist").read_bytes())["CFBundleShortVersionString"]
for page in (guide.html, checklist):
    assert "archive/refs/tags/v" + version + ".zip" in page
    for term in ("myteam_ssh", "myteam_recall", "MyteamPhone.xcodeproj", "install.py", "myteam.sale/remote"):
        assert term in page, term
for page in (guide, home):
    assert any(link.path == "agent.txt" for link in page.links)
for link in home.links:
    if link.path == "guide.html" and link.fragment:
        assert link.fragment in guide.ids, link
assert "上线前补充" not in Page("privacy.html").html
print("PASS: guide chapters, offline links, homepage and privacy")
