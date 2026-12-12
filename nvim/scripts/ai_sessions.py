"""Local Git and privacy helpers for alif.sessions. Input and output use stdin/stdout."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

RECORD = re.compile(r'\.ai-sessions/\d{4}-\d\d-\d\d-[\w.-]+\.md')
MASK = '[redacted]'
PRIVATE = [
    r'-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)',
    r'(?:/Users/|/home/|~/|[a-z]:[\\/]Users[\\/])[^\s`"\'<>]+',
    r'[\w.+-]+@[\w.-]+\.[a-z]{2,}',
    r'https?://[^\s/]+:[^\s/]+@[^\s]+',
    r'\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|AIza)[\w-]{8,}',
    r'\beyJ[\w-]+\.[\w-]+\.[\w-]+',
    r'\b(?:\+?1[ .-]?)?\(?\d{3}\)?[ .-]\d{3}[ .-]\d{4}\b',
]


def redact(text, literals):
    for value in sorted(filter(None, literals), key=len, reverse=True):
        text = text.replace(value, MASK)
    for pattern in PRIVATE:
        text = re.sub(pattern, MASK, text, flags=re.I)
    return re.sub(
        r'''(?i)(\b(?:[\w-]*?(?:secret|token|password|passwd|api[_ -]?key)|authorization|bearer)\b["']?\s*(?:[:=]\s*|\s+)(?:bearer\s+)?)(?!"?\[redacted\])(?:"[^"\n]*"|'[^'\n]*'|[^\s,`]+)''',
        lambda m: m[1] + MASK, text)


def git(*args, data=None):
    result = subprocess.run(['git', '--no-pager', '-c', 'core.quotePath=false', *args],
                            input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode:
        raise ValueError('Git could not read this revision or file.')
    return result.stdout.decode('utf-8', 'replace')


def history(path, line, source):
    # See session 2026-12-12-session-records, turn 2. Unsaved edits can shift line numbers.
    blame = git('blame', '--porcelain', '--contents', '-', '-L', f'{line},{line}',
                '--', path, data=source.encode())
    sha, original = blame.splitlines()[0].split()[:2]
    if not sha.strip('0'):
        raise ValueError('This line has uncommitted changes. Commit it to trace its history.')
    name = re.search(r'^filename (.+)$', blame, re.M)[1]
    if name.startswith('"'):
        raise ValueError('Cannot trace a filename containing special characters.')
    log = git('log', '--no-color', '--no-ext-diff', '--no-textconv', '--no-notes',
              '--format=%x00%H%n%as%n%s%n%(trailers:key=AI-Session,valueonly)%n%(trailers:key=AI-Turn,valueonly)',
              '-L', f'{original},{original}:{name}', sha)
    versions = []
    for block in log.split('\0')[1:]:
        header, _, diff = block.partition('\ndiff --git ')
        fields = header.split('\n')
        if not diff:
            continue
        paths = [s for s in fields[3:] if RECORD.fullmatch(s)]
        turns = [s for s in fields[3:] if s.isdigit()]
        patch = diff[diff.find('\n@@'):].strip().splitlines()
        versions.append(dict(sha=fields[0], date=fields[1], subject=fields[2],
                             records=paths, turns=turns, patch=patch))
    if not versions:
        raise ValueError('No Git line history found.')
    return versions


def record(path, action, req):
    if not RECORD.fullmatch(path):
        raise ValueError('Invalid session filename.')
    file = Path(path)
    if file.parent.is_symlink() or file.is_symlink() or (file.exists() and not file.is_file()):
        raise ValueError('Session must be a regular project file.')
    old = file.read_bytes() if file.exists() else None
    revision = hashlib.sha256(old).hexdigest() if old is not None else ''
    if action == 'open':
        return dict(text=old.decode() if old is not None else '', revision=revision)
    if revision != req['revision']:
        raise ValueError('Session changed on disk. Reopen it before saving.')
    clean = redact(req['text'], req['literals'])
    if clean != req['text']:
        return dict(review=clean)
    file.parent.mkdir(mode=0o700, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=file.parent, delete=False) as tmp:
        tmp.write(clean.encode())
    try:
        os.replace(tmp.name, file)
    finally:
        Path(tmp.name).unlink(missing_ok=True)
    return dict(revision=hashlib.sha256(clean.encode()).hexdigest())


def main(req):
    action = req['action']
    if action == 'history':
        return history(req['path'], req['line'], req['source'])
    if action == 'link':
        path = req['path']
        if not RECORD.fullmatch(path):
            raise ValueError('Invalid session path.')
        try:
            staged = git('show', ':' + path)
        except ValueError:
            raise ValueError('Stage the session with your code before linking it.')
        if staged != Path(path).read_text():
            raise ValueError('Session changed. Review and stage the latest version.')
        if redact(staged, req['literals']) != staged:
            raise ValueError('Possible private data. Review with :AISession before linking.')
        turn = req['turn']
        if turn and not re.search(r'^### ' + re.escape(turn) + r'\. ', staged, re.M):
            raise ValueError('That turn is missing from the staged record.')
        return True
    if action == 'read':
        if not RECORD.fullmatch(req['path']) or not re.fullmatch('[a-f0-9]{40,64}', req['sha']):
            raise ValueError('Invalid session reference.')
        return redact(git('show', req['sha'] + ':' + req['path']), req['literals'])
    if action == 'list':
        if Path('.ai-sessions').is_symlink():
            raise ValueError('Session directory must be inside this project.')
        return sorted((str(p) for p in Path('.ai-sessions').glob('*.md')
                       if RECORD.fullmatch(str(p)) and not p.is_symlink()), reverse=True)
    if action in ('open', 'save'):
        return record(req['path'], action, req)
    raise ValueError('Unknown action.')


if __name__ == '__main__':
    try:
        print(json.dumps(main(json.load(sys.stdin))))
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as err:
        print(json.dumps(dict(error=str(err) if type(err) is ValueError else 'Could not process session.')))
