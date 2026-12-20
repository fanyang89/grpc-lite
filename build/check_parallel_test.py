import os
import signal
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import check_parallel as runner


class ParallelCheck(unittest.TestCase):
    def setUp(self):
        Path(".zig-cache").mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=".zig-cache")
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)

    def job(self, name, script):
        return name, ["bash", "-ec", script], {"WORK": str(self.work)}

    def test_serial(self):
        jobs = [
            self.job("first", 'touch "$WORK/ready"'),
            self.job("second", 'test -f "$WORK/ready"'),
        ]
        self.assertEqual(runner.schedule(jobs, 1, self.work), 0)

    def test_failure_stops_siblings_and_queue(self):
        jobs = [
            self.job(
                "slow",
                "trap 'touch \"$WORK/stopped\"; exit' TERM; "
                'touch "$WORK/ready"; sleep 30',
            ),
            self.job(
                "fail",
                'for i in {1..100}; do test ! -f "$WORK/ready" || '
                "exit 23; sleep .02; done; exit 1",
            ),
            self.job("queued", 'touch "$WORK/ran"'),
        ]
        self.assertEqual(runner.schedule(jobs, 2, self.work), 23)
        self.assertTrue((self.work / "stopped").exists())
        self.assertFalse((self.work / "ran").exists())

    def test_interrupt(self):
        job = self.job("interrupt", 'kill -INT "$PPID"; sleep 30')
        self.assertEqual(runner.schedule([job], 1, self.work), 128 + signal.SIGINT)

    def test_small_host(self):
        with patch.object(os, "sched_getaffinity", return_value={0, 1}):
            self.assertEqual(runner.capacity(), 1)


if __name__ == "__main__":
    unittest.main()
