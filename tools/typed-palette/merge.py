"""Replay definition merges in disposable Source stores."""
from tempfile import TemporaryDirectory
import subprocess

from compare import BASE, LANG, case, colors, record


def merge(single, left, right, field):
    with TemporaryDirectory() as directory:
        def graph(*args, source='', status=0):
            r = subprocess.run([LANG, 'graph', directory + '/store', *args],
                               text=True, input=source, capture_output=True)
            assert r.returncode == status, (args, r.stdout, r.stderr)
            return r.stdout.strip()

        def put(branch, text):
            graph('open', branch, 'draft-' + branch)
            graph('put', 'draft-' + branch, 'appearance', source=record(colors(text)) if single else text)
            graph('check', 'draft-' + branch)
            graph('commit', 'draft-' + branch, 'change')

        put('main', BASE)
        for branch, text in [('anna', left), ('ben', right)]:
            graph('merge', branch, 'main')
            put(branch, text)
        graph('merge', 'main', 'anna')
        conflict = single or field == 'accent'
        graph('merge', 'main', 'ben', 'proposal', status=3 if conflict else 0)
        if conflict:
            key = 'PALETTE' if single else 'ACCENT'
            assert graph('conflicts', 'proposal').startswith('both appearance.' + key + ' ')
            print(field, 'conflict', key)
        else:
            graph('check', 'main')
            expected = (case('merged') if field == 'window'
                        else left.replace('101418', '00BB00'))
            for key, rgb in colors(expected).items():
                assert graph('show', 'main', 'appearance.' + key.upper()).endswith(rgb)
            print(field, 'merged all seven scalars')


if __name__ == '__main__':
    for single in [False, True]:
        for field, old in [('desktop', '101418'), ('accent', '2F6FD0')]:
            merge(single, BASE.replace('2F6FD0', 'CC0000'), BASE.replace(old, '00BB00'), field)
        merge(single, case('anna'), case('ben'), 'window')
