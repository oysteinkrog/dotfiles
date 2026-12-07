"""process_queue: a full GPU waits for a retry, any other error fails the recording."""

from __future__ import annotations

import pytest

from meetrec import process


@pytest.fixture
def queue(tmp_path, monkeypatch):
    monkeypatch.setenv("MEETREC_ROOT", str(tmp_path))
    started = []
    monkeypatch.setattr(
        process.subprocess, "run", lambda cmd, **kw: started.append(cmd)
    )
    (tmp_path / ".queue" / "rec1").mkdir(parents=True)
    return tmp_path, started


def test_gpu_out_of_memory_stays_queued(queue, monkeypatch):
    root, started = queue

    def boom(d):
        raise RuntimeError("CUDA failed with error out of memory")

    monkeypatch.setattr(process, "process", boom)
    process.process_queue()
    assert (root / ".queue" / "rec1" / "gpu_retries").read_text() == "1"
    assert any("--on-active=600" in c for c in started[0])
    assert not (root / ".failed").exists()


def test_gpu_retries_run_out(queue, monkeypatch):
    root, _ = queue
    (root / ".queue" / "rec1" / "gpu_retries").write_text(str(process.GPU_RETRY_MAX))
    monkeypatch.setattr(
        process,
        "process",
        lambda d: (_ for _ in ()).throw(RuntimeError("CUDA error: out of memory")),
    )
    process.process_queue()
    assert (root / ".failed" / "rec1").exists()


def test_other_errors_fail(queue, monkeypatch):
    root, _ = queue
    monkeypatch.setattr(
        process, "process", lambda d: (_ for _ in ()).throw(ValueError("bad"))
    )
    process.process_queue()
    assert (root / ".failed" / "rec1").exists()


def test_detects_oom_text():
    assert process.gpu_out_of_memory(
        RuntimeError("CUDA failed with error out of memory")
    )
    assert not process.gpu_out_of_memory(MemoryError("out of memory"))
