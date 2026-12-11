#!/usr/bin/env python3
"""
Performance Testing, Benchmarking and Workload Generation.

Features:
- Configurable concurrent HTTP workload generation.
- Multiple workload distributions.
- Warm-up and measurement phases.
- Latency percentiles and throughput.
- HTTP status and error classification.
- Reproducible random workload generation.
- CSV and JSON reporting.
- Resource-safe execution and validation.
- Built-in tests.

Python 3.10+
Standard library only.
"""

from __future__ import annotations

import argparse
import asyncio
import csv
import json
import math
import random
import statistics
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from collections import Counter
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from enum import Enum
from pathlib import Path
from typing import Any
from concurrent.futures import ThreadPoolExecutor


class ConfigurationError(ValueError):
    pass


class BenchmarkError(RuntimeError):
    pass


class WorkloadType(str, Enum):
    UNIFORM = "uniform"
    BURST = "burst"
    MIXED = "mixed"


@dataclass(frozen=True)
class WorkloadConfig:
    target_url: str
    concurrency: int = 10
    duration_seconds: float = 10.0
    warmup_seconds: float = 2.0
    timeout_seconds: float = 5.0
    request_rate: float = 0.0
    workload_type: WorkloadType = WorkloadType.UNIFORM
    seed: int = 42
    max_requests: int = 100000
    allow_remote: bool = False

    def validate(self) -> None:
        parsed = urllib.parse.urlparse(self.target_url)

        if parsed.scheme not in {"http", "https"}:
            raise ConfigurationError("Only HTTP and HTTPS are supported.")

        if not parsed.hostname:
            raise ConfigurationError("A valid hostname is required.")

        if parsed.username or parsed.password:
            raise ConfigurationError("Credentials in URLs are prohibited.")

        if parsed.port is not None and not 1 <= parsed.port <= 65535:
            raise ConfigurationError("Invalid target port.")

        if not 1 <= self.concurrency <= 500:
            raise ConfigurationError("Concurrency must be between 1 and 500.")

        if not 0.1 <= self.duration_seconds <= 3600:
            raise ConfigurationError("Duration must be between 0.1 and 3600 seconds.")

        if not 0 <= self.warmup_seconds <= 300:
            raise ConfigurationError("Invalid warm-up duration.")

        if not 0.1 <= self.timeout_seconds <= 120:
            raise ConfigurationError("Invalid request timeout.")

        if not 0 <= self.request_rate <= 100000:
            raise ConfigurationError("Invalid request rate.")

        if not 1 <= self.max_requests <= 10000000:
            raise ConfigurationError("Invalid maximum request count.")

        if not self.allow_remote:
            import ipaddress
            import socket

            try:
                addresses = socket.getaddrinfo(
                    parsed.hostname, parsed.port or 80
                )
                for address in addresses:
                    ip = ipaddress.ip_address(address[4][0])
                    if not ip.is_loopback:
                        raise ConfigurationError(
                            "Remote targets require --allow-remote."
                        )
            except socket.gaierror as exc:
                raise ConfigurationError(
                    f"Cannot resolve target: {exc}"
                ) from exc


@dataclass
class RequestResult:
    latency_ms: float
    status_code: int | None
    error: str | None
    timestamp: float
    response_bytes: int = 0


@dataclass
class BenchmarkReport:
    target: str
    started_at: str
    duration_seconds: float
    total_requests: int
    successful_requests: int
    failed_requests: int
    throughput_rps: float
    latency_ms: dict[str, float]
    status_codes: dict[str, int]
    errors: dict[str, int]
    response_bytes: int
    workload: str

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


class WorkloadGenerator:
    """Produces deterministic workload delays and request variants."""

    def __init__(self, config: WorkloadConfig):
        self.config = config
        self.random = random.Random(config.seed)

    def next_delay(self) -> float:
        if self.config.request_rate == 0:
            return 0.0

        base = 1.0 / self.config.request_rate

        if self.config.workload_type == WorkloadType.BURST:
            return self.random.choice([0.0, 0.0, base, base * 5])

        if self.config.workload_type == WorkloadType.MIXED:
            return self.random.expovariate(self.config.request_rate)

        return base

    def next_url(self) -> str:
        parsed = urllib.parse.urlparse(self.config.target_url)

        query = urllib.parse.parse_qsl(
            parsed.query, keep_blank_values=True
        )
        query.append(("benchmark_id", str(self.random.randrange(1000000))))

        return urllib.parse.urlunparse(
            parsed._replace(
                query=urllib.parse.urlencode(query)
            )
        )


class HttpBenchmark:
    def __init__(self, config: WorkloadConfig):
        config.validate()
        self.config = config
        self.generator = WorkloadGenerator(config)
        self.results: list[RequestResult] = []
        self.stop_event = asyncio.Event()
        self.started_at = ""

    def _request(self) -> RequestResult:
        url = self.generator.next_url()
        start = time.perf_counter()

        try:
            request = urllib.request.Request(
                url,
                headers={
                    "User-Agent": "PerformanceBenchmark/1.0",
                    "Accept": "application/json,text/plain,*/*",
                },
                method="GET",
            )

            with urllib.request.urlopen(
                request, timeout=self.config.timeout_seconds
            ) as response:
                body = response.read(1024 * 1024 + 1)

                if len(body) > 1024 * 1024:
                    raise BenchmarkError("Response exceeds 1 MiB limit.")

                status = response.status
                response_bytes = len(body)

            error = None

        except urllib.error.HTTPError as exc:
            status = exc.code
            response_bytes = 0
            error = f"HTTP_{exc.code}"

        except urllib.error.URLError as exc:
            status = None
            response_bytes = 0
            error = "NETWORK_ERROR"

        except (TimeoutError, OSError):
            status = None
            response_bytes = 0
            error = "REQUEST_ERROR"

        except BenchmarkError:
            status = None
            response_bytes = 0
            error = "RESPONSE_TOO_LARGE"

        return RequestResult(
            latency_ms=(time.perf_counter() - start) * 1000,
            status_code=status,
            error=error,
            timestamp=time.time(),
            response_bytes=response_bytes,
        )

    async def _worker(
        self,
        executor: ThreadPoolExecutor,
        deadline: float,
        warmup: bool = False,
    ) -> None:
        loop = asyncio.get_running_loop()

        while time.perf_counter() < deadline:
            delay = self.generator.next_delay()

            if delay:
                await asyncio.sleep(delay)

            if time.perf_counter() >= deadline:
                break

            result = await loop.run_in_executor(
                executor, self._request
            )

            if not warmup:
                self.results.append(result)

            if len(self.results) >= self.config.max_requests:
                self.stop_event.set()
                break

            if self.stop_event.is_set():
                break

    async def run(self) -> BenchmarkReport:
        self.started_at = datetime.now(timezone.utc).isoformat()

        with ThreadPoolExecutor(
            max_workers=self.config.concurrency,
            thread_name_prefix="benchmark"
        ) as executor:

            if self.config.warmup_seconds:
                warmup_deadline = (
                    time.perf_counter() + self.config.warmup_seconds
                )

                await asyncio.gather(*[
                    self._worker(
                        executor, warmup_deadline, warmup=True
                    )
                    for _ in range(self.config.concurrency)
                ])

            self.results.clear()
            self.stop_event.clear()

            start = time.perf_counter()
            deadline = start + self.config.duration_seconds

            await asyncio.gather(*[
                self._worker(executor, deadline)
                for _ in range(self.config.concurrency)
            ])

            actual_duration = max(time.perf_counter() - start, 0.000001)

        return self.create_report(actual_duration)

    def create_report(self, duration: float) -> BenchmarkReport:
        latencies = sorted(r.latency_ms for r in self.results)

        def percentile(value: float) -> float:
            if not latencies:
                return 0.0

            index = math.ceil(value * len(latencies)) - 1
            return round(latencies[max(0, index)], 3)

        successful = sum(
            r.status_code is not None
            and 200 <= r.status_code < 400
            and r.error is None
            for r in self.results
        )

        statuses = Counter(
            str(r.status_code)
            for r in self.results
            if r.status_code is not None
        )

        errors = Counter(
            r.error for r in self.results if r.error
        )

        return BenchmarkReport(
            target=self.config.target_url,
            started_at=self.started_at,
            duration_seconds=round(duration, 3),
            total_requests=len(self.results),
            successful_requests=successful,
            failed_requests=len(self.results) - successful,
            throughput_rps=round(
                len(self.results) / duration, 3
            ),
            latency_ms={
                "min": round(min(latencies), 3) if latencies else 0,
                "mean": round(statistics.fmean(latencies), 3)
                if latencies else 0,
                "median": percentile(0.50),
                "p90": percentile(0.90),
                "p95": percentile(0.95),
                "p99": percentile(0.99),
                "max": round(max(latencies), 3) if latencies else 0,
            },
            status_codes=dict(statuses),
            errors=dict(errors),
            response_bytes=sum(
                r.response_bytes for r in self.results
            ),
            workload=self.config.workload_type.value,
        )


def save_report(report: BenchmarkReport, output: Path) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)

    temporary = output.with_suffix(output.suffix + ".tmp")

    if output.suffix.lower() == ".csv":
        with temporary.open(
            "w", newline="", encoding="utf-8"
        ) as file:
            writer = csv.writer(file)
            writer.writerow(["metric", "value"])

            for key, value in report.to_dict().items():
                writer.writerow([
                    key,
                    json.dumps(value, sort_keys=True)
                    if isinstance(value, (dict, list))
                    else value,
                ])
    else:
        with temporary.open("w", encoding="utf-8") as file:
            json.dump(
                report.to_dict(), file, indent=2, sort_keys=True
            )
            file.write("\n")

    temporary.replace(output)


def print_report(report: BenchmarkReport) -> None:
    print("\n========== PERFORMANCE REPORT ==========")
    print(f"Target:       {report.target}")
    print(f"Duration:     {report.duration_seconds:.3f} seconds")
    print(f"Requests:     {report.total_requests}")
    print(f"Successful:   {report.successful_requests}")
    print(f"Failed:       {report.failed_requests}")
    print(f"Throughput:   {report.throughput_rps:.2f} requests/sec")
    print("\nLatency (ms):")

    for name, value in report.latency_ms.items():
        print(f"  {name:10} {value:10.3f}")

    print("\nHTTP status codes:", report.status_codes)
    print("Errors:", report.errors)
    print("Response bytes:", report.response_bytes)
    print("========================================\n")


def run_tests() -> None:
    config = WorkloadConfig(
        target_url="http://127.0.0.1:8000/",
        concurrency=2,
        duration_seconds=1,
        warmup_seconds=0,
    )

    generator = WorkloadGenerator(config)

    assert generator.next_delay() == 0
    assert "benchmark_id" in generator.next_url()

    benchmark = HttpBenchmark(config)

    benchmark.results = [
        RequestResult(10, 200, None, 1.0, 100),
        RequestResult(20, 200, None, 2.0, 150),
        RequestResult(30, 500, "HTTP_500", 3.0, 0),
        RequestResult(40, None, "NETWORK_ERROR", 4.0, 0),
    ]

    report = benchmark.create_report(2.0)

    assert report.total_requests == 4
    assert report.successful_requests == 2
    assert report.failed_requests == 2
    assert report.latency_ms["median"] == 20
    assert report.latency_ms["p95"] == 40
    assert report.status_codes["200"] == 2

    print("All Python tests passed.")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="HTTP performance testing and workload generation."
    )

    parser.add_argument(
        "--url", default="http://127.0.0.1:8000/"
    )
    parser.add_argument("--concurrency", type=int, default=10)
    parser.add_argument("--duration", type=float, default=10)
    parser.add_argument("--warmup", type=float, default=2)
    parser.add_argument("--timeout", type=float, default=5)
    parser.add_argument("--rate", type=float, default=0)
    parser.add_argument(
        "--workload",
        choices=[item.value for item in WorkloadType],
        default="uniform",
    )
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--max-requests", type=int, default=100000)
    parser.add_argument("--allow-remote", action="store_true")
    parser.add_argument("--output", type=Path, default=Path("benchmark.json"))
    parser.add_argument("--test", action="store_true")

    return parser.parse_args()


async def main() -> None:
    args = parse_args()

    if args.test:
        run_tests()
        return

    config = WorkloadConfig(
        target_url=args.url,
        concurrency=args.concurrency,
        duration_seconds=args.duration,
        warmup_seconds=args.warmup,
        timeout_seconds=args.timeout,
        request_rate=args.rate,
        workload_type=WorkloadType(args.workload),
        seed=args.seed,
        max_requests=args.max_requests,
        allow_remote=args.allow_remote,
    )

    benchmark = HttpBenchmark(config)

    try:
        print("Starting performance test...")
        report = await benchmark.run()
        print_report(report)
        save_report(report, args.output)
        print(f"Report saved to {args.output.resolve()}")

    except (ConfigurationError, BenchmarkError, OSError) as exc:
        print(f"Benchmark failed: {exc}", file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        print("\nBenchmark interrupted.", file=sys.stderr)
        raise SystemExit(130)
