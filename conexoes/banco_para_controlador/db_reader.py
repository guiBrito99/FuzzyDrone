import http.client
import json
import time


class DbTelemetryReader:
    """Le a telemetria mais recente do FuzzyDroneDbServer (HTTP :8081) para o controlador."""

    def __init__(self, host: str = "127.0.0.1", port: int = 8081, timeout: float = 0.5):
        self.host = host
        self.port = int(port)
        self.timeout = float(timeout)
        self._conn = None
        self.ok_count = 0
        self.not_ready_count = 0
        self.err_count = 0
        self.latencies_ms = []
        self.last_error = ""

    def _get_conn(self):
        if self._conn is None:
            self._conn = http.client.HTTPConnection(self.host, self.port, timeout=self.timeout)
        return self._conn

    def _reset_conn(self):
        if self._conn is not None:
            try:
                self._conn.close()
            except Exception:
                pass
            self._conn = None

    def get_latest_telemetry(self):
        """Retorna (ok, dict_ou_None, dt_ms)."""
        t0 = time.perf_counter()
        try:
            conn = self._get_conn()
            conn.request("GET", "/telemetria/ultimo", headers={"Connection": "keep-alive"})
            resp = conn.getresponse()
            raw = resp.read().decode("utf-8", errors="ignore")
            dt_ms = (time.perf_counter() - t0) * 1000.0

            if resp.status == 200:
                data = json.loads(raw)
                self.ok_count += 1
                self.latencies_ms.append(dt_ms)
                return True, data, dt_ms
            if resp.status == 404:
                self.not_ready_count += 1
                return False, None, dt_ms

            self.err_count += 1
            self.last_error = f"HTTP {resp.status}: {raw}"
            return False, None, dt_ms
        except Exception as e:
            dt_ms = (time.perf_counter() - t0) * 1000.0
            self.err_count += 1
            self.last_error = str(e)
            self._reset_conn()
            return False, None, dt_ms

    def get_stats(self) -> dict:
        if self.latencies_ms:
            avg_ms = sum(self.latencies_ms) / len(self.latencies_ms)
            min_ms = min(self.latencies_ms)
            max_ms = max(self.latencies_ms)
        else:
            avg_ms = min_ms = max_ms = 0.0
        return {
            "ok": self.ok_count,
            "not_ready": self.not_ready_count,
            "err": self.err_count,
            "avg_ms": round(avg_ms, 2),
            "min_ms": round(min_ms, 2),
            "max_ms": round(max_ms, 2),
            "last_error": self.last_error,
        }

    def close(self):
        self._reset_conn()