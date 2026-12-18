#!/usr/bin/env python3
"""Checks the App Store listing copy in docs/app-store.md (Part 2, section 4) against App Store Connect's limits and
prints each field's length. A field is a ```text block right after a `<!-- listing: <field> <limit> -->` comment.
Keywords are counted in bytes (App Store Connect's rule), must be comma-separated with no spaces after commas, and
shouldn't repeat a word of the name or subtitle. Exits non-zero on a problem.
Usage: scripts/check-listing.py"""
import os, re, sys

DOC = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'docs', 'app-store.md')
text = open(DOC, encoding='utf-8').read()
fields = {m[1]: (int(m[2]), m[3].rstrip('\n'))
          for m in re.finditer(r'<!-- listing: (\S+) (\d+) -->\s*```text\n(.*?)```', text, re.S)}
problems = []
for want in ('name', 'subtitle', 'promotional-text', 'keywords', 'description', 'whats-new'):
    if want not in fields: problems.append(f'no {want} block')
for name, (limit, value) in fields.items():
    n = len(value.encode('utf-8')) if name == 'keywords' else len(value)
    unit = 'bytes' if name == 'keywords' else 'characters'
    print(f'{name:18} {n:5} / {limit} {unit}' + ('' if '\n' in value else f'   {value}'))
    if n > limit: problems.append(f'{name} is {n - limit} {unit} over')
    if not value.strip(): problems.append(f'{name} is empty')
    if re.search(r'[\w.+-]+@[\w-]+\.\w', value): problems.append(f'{name} has an email address')
if 'name' in fields and 'subtitle' in fields:
    name_words = set(re.findall(r'[a-z]+', fields['name'][1].lower()))
    sub_words = set(re.findall(r'[a-z]+', fields['subtitle'][1].lower()))
    dup_ns = sorted(name_words & sub_words)
    if dup_ns: problems.append('subtitle repeats words of the name: ' + ', '.join(dup_ns))
if 'keywords' in fields:
    kw = fields['keywords'][1]
    words = kw.split(',')
    if ', ' in kw or kw != kw.strip(): problems.append('keywords: no spaces around commas (they count)')
    if len(set(words)) != len(words): problems.append('keywords: a keyword is repeated')
    used = set(re.findall(r'[a-z]+', (fields.get('name', (0, ''))[1] + ' ' + fields.get('subtitle', (0, ''))[1]).lower()))
    dup = sorted({w for k in words for w in re.findall(r'[a-z]+', k.lower())} & used)
    if dup: problems.append('keywords repeat words of the name or subtitle: ' + ', '.join(dup))
print('listing checks: ' + ('all passed' if not problems else 'FAILED: ' + '; '.join(problems)))
sys.exit(1 if problems else 0)
