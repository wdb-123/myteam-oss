#!/usr/bin/env python3
"""打印 CHANGELOG.md 里某个版本的段落，给 GitHub Release 用。

用法：python3 scripts/release-notes.py 0.26.40 [CHANGELOG.md]
第一行输出标题（Myteam 0.26.40 · 小标题），其余是正文；找不到版本时只输出标题。
"""
import re
import sys

version = sys.argv[1].lstrip('v')
path = sys.argv[2] if len(sys.argv) > 2 else 'CHANGELOG.md'
lines = open(path, encoding='utf-8').read().splitlines()
head = re.compile(r'^(#+)\s*Myteam\s+' + re.escape(version) + r'(?:\s*·\s*(.*?))?\s*$')
title, body, level = f'Myteam {version}', [], None
for line in lines:
    m = head.match(line)
    if level is None:
        if m:
            level = len(m.group(1))
            if m.group(2):
                title += ' · ' + m.group(2)
        continue
    h = re.match(r'^(#+)\s', line)
    if h and len(h.group(1)) <= level:
        break
    body.append(line)
while body and not body[0].strip():
    body.pop(0)
while body and not body[-1].strip():
    body.pop()
print(title)
print('\n'.join(body))
