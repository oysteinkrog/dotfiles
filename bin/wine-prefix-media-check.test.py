"""Tests for wine-prefix-media-check, on small made-up prefixes.

Run: uv run --no-project --python 3.13 --with pytest pytest test_wine_prefix_media_check.py -q
"""
import os
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).with_name('wine-prefix-media-check')
TEMP = 'drive_c/users/u/AppData/Local/Temp'


def put(prefix, name, data):
    path = prefix / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def run(shared, *prefixes):
    r = subprocess.run([sys.executable, str(SCRIPT), str(shared), *map(str, prefixes)],
                       capture_output=True, text=True, check=False)
    return r.returncode, [line.split('\t') for line in r.stdout.splitlines()], r.stderr


@pytest.fixture
def shared(tmp_path):
    p = tmp_path / 'shared'
    put(p, f'{TEMP}/a.mp4', b'video one')
    put(p, f'{TEMP}/a.jpg', b'picture')
    put(p, 'drive_c/ProgramData/x.sqlite3', b'database')
    return p


@pytest.fixture
def copy(tmp_path):
    p = tmp_path / 'copy'
    (p / 'drive_c').mkdir(parents=True)
    return p


def test_an_empty_prefix_may_go(shared, copy):
    put(copy, 'drive_c/windows/notepad.exe', b'MZ')
    put(copy, 'drive_c/windows/icon.png', b'a program icon')
    code, rows, _ = run(shared, copy)
    assert code == 0 and rows[0][0] == 'none'


def test_the_same_files_under_another_name_may_go(shared, copy):
    put(copy, 'drive_c/elsewhere/b.MP4', b'video one')
    put(copy, 'drive_c/y.db', b'database')
    code, rows, _ = run(shared, copy)
    assert code == 0 and rows[0][0] == 'same'


@pytest.mark.parametrize('name', ['v.mp4', 'v.AVI', 'v.take', 'v.jpg', 'x.take/part.bin'])
@pytest.mark.parametrize('data', [b'video two', b'a longer one'])
def test_a_file_the_shared_prefix_lacks_keeps_it(shared, copy, name, data):
    # b'video two' has the size of the shared video, so only the sha256 tells them apart.
    put(copy, f'{TEMP}/a.mp4', b'video one')
    put(copy, f'{TEMP}/{name}', data)
    code, rows, _ = run(shared, copy)
    assert code == 1 and rows[0][0] == 'differs'


def test_a_video_in_a_program_folder_counts(shared, copy):
    put(copy, 'drive_c/windows/temp/v.mp4', b'video two')
    assert run(shared, copy)[1][0][0] == 'differs'


@pytest.mark.parametrize('name', ['v.mp4', 'v.take', 'x.take/part.bin', 'hive/v.jpg', 'windows/v.png',
                                  'dosdevices/v.mp4'])
def test_a_file_beside_drive_c_keeps_it(shared, copy, name):
    put(copy, name, b'video two')
    code, rows, _ = run(shared, copy)
    assert code == 1 and rows[0][0] == 'differs'


@pytest.mark.parametrize('name', ['hive/x.db', 'store.dat'])
def test_a_database_beside_drive_c_keeps_it(shared, copy, name):
    put(copy, name, b'SQLite format 3\x00' + b'x' * 600)
    code, rows, _ = run(shared, copy)
    assert code == 1 and rows[0][0] == 'db-only'


def test_a_file_beside_drive_c_of_the_shared_prefix_counts_as_kept(shared, copy):
    put(shared, 'hive/v.mp4', b'video two')
    put(copy, 'drive_c/v.mp4', b'video two')
    code, rows, _ = run(shared, copy)
    assert code == 0 and rows[0][0] == 'same'


def test_the_links_in_dosdevices_are_not_followed(shared, copy, tmp_path):
    put(tmp_path, 'home/private.mp4', b'somebody')
    (copy / 'dosdevices').mkdir()
    (copy / 'dosdevices/z:').symlink_to(tmp_path / 'home')
    code, rows, _ = run(shared, copy)
    assert code == 0 and rows[0][0] == 'none'


def test_a_changed_database_is_its_own_group(shared, copy):
    put(copy, f'{TEMP}/a.mp4', b'video one')
    put(copy, 'drive_c/ProgramData/x.sqlite3', b'written by a test')
    code, rows, _ = run(shared, copy)
    assert code == 1 and rows[0][0] == 'db-only'


@pytest.mark.parametrize('name', ['x.db-wal', 'x.sqlite3-journal', 'x.SDF'])
def test_the_side_files_of_a_database_count(shared, copy, name):
    put(copy, f'drive_c/ProgramData/{name}', b'rows')
    assert run(shared, copy)[1][0][0] == 'db-only'


def test_a_database_with_another_ending_is_found(shared, copy):
    put(copy, 'drive_c/ProgramData/store.dat', b'SQLite format 3\x00' + b'x' * 600)
    assert run(shared, copy)[1][0][0] == 'db-only'


def test_links_are_not_followed(shared, copy, tmp_path):
    put(tmp_path, 'home/Videos/private.mp4', b'somebody')
    (copy / 'drive_c/users/u').mkdir(parents=True)
    (copy / 'drive_c/users/u/Videos').symlink_to(tmp_path / 'home/Videos')
    (copy / 'drive_c/link.mp4').symlink_to(tmp_path / 'home/Videos/private.mp4')
    code, rows, _ = run(shared, copy)
    assert code == 0 and rows[0][0] == 'none'


@pytest.mark.skipif(os.geteuid() == 0, reason='root reads everything')
def test_what_cannot_be_read_keeps_it(shared, copy):
    put(copy, 'drive_c/closed/v.mp4', b'video one')
    (copy / 'drive_c/closed').chmod(0)
    try:
        code, rows, _ = run(shared, copy)
    finally:
        (copy / 'drive_c/closed').chmod(0o700)
    assert code == 1 and rows[0][0] == 'error'


def test_a_missing_or_linked_prefix_is_an_error(shared, copy, tmp_path):
    link = tmp_path / 'link'
    link.symlink_to(copy)
    code, rows, _ = run(shared, tmp_path / 'gone', link)
    assert code == 1 and [r[0] for r in rows] == ['error', 'error']


def test_without_the_shared_prefix_nothing_is_decided(copy, tmp_path):
    code, rows, _ = run(tmp_path / 'gone', copy)
    assert code == 2 and rows == []


def test_no_file_name_is_printed(shared, copy):
    put(copy, f'{TEMP}/Some Person.mp4', b'video two')
    _, rows, err = run(shared, copy)
    assert 'Person' not in str(rows) + err
