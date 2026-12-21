"""Black-box port checks. Run against a compiled binary, never a user's store."""
import argparse
import json
import re
import select
import subprocess
import sys
import tempfile
from pathlib import Path


def lines(rows):
    return ''.join(row + '\n' for row in rows).encode()


def expect(actual, expected):
    if actual != expected:
        i = next((i for i, (a, b) in enumerate(zip(actual, expected)) if a != b),
                 min(len(actual), len(expected)))
        raise AssertionError(f'byte {i}: got {actual[i:i+100]!r}, want {expected[i:i+100]!r}')


def exchange(commands, replies, *args):
    p = subprocess.run([binary, *args], input=lines(commands), capture_output=True,
                       check=True, timeout=10)
    expect(p.stdout, lines(replies))


def test_lifecycle():
    exchange(['status 0', 'done 0', 'cancel 0', 'delta 0 early', 'start 0', 'start 0',
              'status 0', 'delta 0 first', 'done 0', 'done 0', 'cancel 0', 'status 0',
              'delta 0 late', 'start 0', 'delta 0 next', 'cancel 0', 'status 0',
              'done 0', 'cancel 0', 'delta 0 late', 'replay 0 0'],
             ['idle', 'err', 'err', 'err', 'ok', 'err', 'running', 'ok', 'ok', 'err',
              'err', 'done', 'err', 'ok', 'ok', 'ok', 'cancelled', 'err', 'err', 'err',
              '1 delta first', '2 done', '3 delta next', '4 cancel', 'end'])


def test_restart_after_cancel():
    exchange(['start 7', 'cancel 7', 'start 7', 'status 7', 'delta 7 resumed',
              'done 7', 'replay 7 0'],
             ['ok', 'ok', 'ok', 'running', 'ok', 'ok', '1 cancel', '2 delta resumed',
              '3 done', 'end'])


def test_delta_separator():
    exchange(['start 1', 'delta 1:bad', 'delta 1\tbad', 'delta 1  good', 'replay 1 0'],
             ['ok', 'err', 'err', 'ok', '1 delta  good', 'end'])


def test_vectors():
    for case in json.loads(Path(__file__).with_name('journal.json').read_text()):
        rows = []
        commands = ['start 0'] if case['events'] else []
        for seq, event in enumerate(case['events'], 1):
            if event['type'] == 'textDelta':
                cmd, row = 'delta 0 ' + event['text'], 'delta ' + event['text']
            elif event['type'] == 'done':
                row = {'completed': 'done', 'cancelled': 'cancel'}[event['status']]
                cmd = row + ' 0'
            else:
                raise ValueError(event)
            commands.append(cmd)
            rows.append(f'{seq} {row}')
        replies = ['ok'] * len(commands)
        for cursor, seqs in case['queries']:
            commands.append(f'replay 0 {cursor}')
            replies.extend(rows[s - 1] for s in seqs)
            replies.append('end')
        exchange(commands, replies)


def test_isolation():
    commands = [f'start {s}' for s in range(8)] + [f'delta {s} payload-{s}' for s in range(8)]
    commands += ['cancel 7', 'done 1']
    replies = ['ok'] * len(commands)
    for s in reversed(range(8)):
        commands += [f'status {s}', f'replay {s} 0']
        replies += [{7: 'cancelled', 1: 'done'}.get(s, 'running'), f'1 delta payload-{s}']
        if s in (1, 7):
            replies.append('2 done' if s == 1 else '2 cancel')
        replies.append('end')
    exchange(commands, replies)


def test_rejection():
    limit = '🌙' * 256
    bad = ['', 'start', 'start 8', 'delta 8 x', 'done 00', 'start -1', 'done 0 ',
           'canceL 0', 'delta 0', 'delta 0 ', 'delta 0 ' + limit + '!',
           'delta 0 ' + 'x' * 70000 + 'done 0', 'status 0x', 'replay 0 ', 'replay 0 -1',
           'replay 0 1x', 'replay 0 18446744073709551616', 'replay 0 0 0']
    exchange(['start 0', 'delta 0 ' + limit] + bad + ['status 0', 'done 0', 'replay 0 0'],
             ['ok', 'ok'] + ['err'] * len(bad) + ['running', 'ok', '1 delta ' + limit, '2 done', 'end'])


def test_window():
    rows = [f'{i} delta v{i}' for i in range(1, 34)]
    exchange(['start 3'] + [f'delta 3 v{i}' for i in range(1, 33)] +
             ['replay 3 0', 'delta 3 v33', 'replay 3 0', 'replay 3 34', 'replay 3 1',
              'replay 3 32', 'replay 3 33', 'done 3', 'replay 3 1', 'replay 3 33'],
             ['ok'] * 33 + rows[:32] + ['end', 'ok', 'gap', 'gap'] + rows[1:] +
             ['end', rows[-1], 'end', 'end', 'ok', 'gap', '34 done', 'end'])


def test_pipe():
    with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as p:
        try:
            p.stdin.write(b'start 1\ndel')
            if not select.select([p.stdout], [], [], 3)[0]:
                raise AssertionError('no live response')
            expect(p.stdout.read(3), b'ok\n')
            out, _ = p.communicate(b'ta 1 split\nreplay 1 0\ndone 1', timeout=5)
            expect(out, b'ok\n1 delta split\nend\n')
            if p.returncode:
                raise AssertionError(p.returncode)
        finally:
            if p.poll() is None:
                p.kill()


def test_durable_replay():
    # Future parity requirement, deliberately stronger than the ring-only slice.
    with tempfile.TemporaryDirectory() as store:
        exchange(['start 2'] + [f'delta 2 d{i}' for i in range(40)] + ['done 2'],
                 ['ok'] * 42, '--store', store)
        exchange(['replay 2 0', 'start 2', 'cancel 2', 'replay 2 41'],
                 [f'{i+1} delta d{i}' for i in range(40)] + ['41 done', 'end', 'ok', 'ok', '42 cancel', 'end'],
                 '--store', store)


def profile():
    if sys.platform != 'darwin':
        raise SystemExit('peak footprint and RSS gate requires macOS')
    count = 4096
    def payload(s, n):
        return f'{s}:{n}:'.ljust(1024, chr(65 + s))

    with tempfile.TemporaryFile() as source:
        source.write(lines(f'start {s}' for s in range(8)))
        for n in range(1, count + 1):
            source.write(lines(f'delta {s} {payload(s, n)}' for s in range(8)))
        source.write(lines(f'replay {s} {count - 32}' for s in range(8)))
        expected = b'ok\n' * (8 * (count + 1))
        for s in range(8):
            expected += lines(f'{n} delta {payload(s, n)}' for n in range(count - 31, count + 1)) + b'end\n'
        source.seek(0)
        p = subprocess.run(['/usr/bin/time', '-l', binary], stdin=source, capture_output=True,
                           check=True, timeout=60)
        expect(p.stdout, expected)
    footprint = int(re.search(rb'(\d+)\s+peak memory footprint', p.stderr)[1])
    rss = int(re.search(rb'(\d+)\s+maximum resident set size', p.stderr)[1])
    size = binary.stat().st_size
    print(f'{8 * count:,} deltas: {size:,} executable, {footprint:,} peak footprint, {rss:,} peak RSS (bytes)')
    if size >= 1_000_000 or max(footprint, rss) >= 10_000_000:
        raise SystemExit('Fire experiment over budget')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path)
    parser.add_argument('--profile', action='store_true')
    parser.add_argument('--require-durable', action='store_true')
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    tests = [test_lifecycle, test_vectors, test_isolation, test_rejection, test_window, test_pipe,
             test_restart_after_cancel, test_delta_separator]
    if args.require_durable:
        tests.append(test_durable_replay)
    failures = []
    for test in tests:
        try:
            test()
        except (AssertionError, subprocess.SubprocessError, BrokenPipeError) as exc:
            failures.append(f'{test.__name__}: {exc}')
    if failures:
        raise SystemExit('\n'.join(failures))
    print(f'{len(tests)} process scenarios passed')
    if args.profile:
        profile()
