"""Run from ios with the ref containing the published landing pages."""
import html
import json
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import urljoin

def document(ref, page):
    source = subprocess.check_output(
        ["git", "show", f"{ref}:landing/{page}/index.html"], text=True
    )
    article = source.split("<h1>", 1)[1].split("</main>", 1)[0]
    title, body = article.split("</h1>", 1)
    updated = re.search(r'<time datetime="([^"]+)">([^<]+)</time>', body)
    sections = [{"title": "", "paragraphs": []}]
    body = body.split("</p>", 1)[1]
    for line in body.splitlines():
        line = line.strip()
        if not line or line in ("<ul>", "</ul>"):
            continue
        item = re.fullmatch(r'<(p|h2|li)(?: id="([^"]+)")?>(.*)</\1>', line)
        if not item:
            raise ValueError(line)
        tag, anchor, text = item.groups()
        text = text.replace("<strong>", "**").replace("</strong>", "**")
        text = text.replace("<code>", "`").replace("</code>", "`")
        def link(match):
            url = urljoin(f"https://curbwatch.io/{page}/", match[1]).replace("/privacy/index.html", "/privacy/")
            if not url.startswith("https://curbwatch.io/privacy/"):
                return match[2]
            return f"[{match[2]}]({url})"
        text = html.unescape(re.sub(r'<a href="([^"]+)">([^<]+)</a>', link, text))
        if "<" in text:
            raise ValueError(text)
        if tag == "h2":
            sections.append({"title": text, "anchor": anchor, "paragraphs": []})
        else:
            sections[-1]["paragraphs"].append(("•  " if tag == "li" else "") + text)
    return dict(title=title, version=updated[1], date=updated[2], sections=sections)

if __name__ == "__main__":
    documents = {key: document(sys.argv[1], key) for key in ["privacy", "terms"]}
    Path("CurbWatch/Resources/CurbWatchLegal.json").write_text(
        json.dumps(documents, ensure_ascii=False, indent=2) + "\n"
    )
