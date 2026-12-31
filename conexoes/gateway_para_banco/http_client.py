import http.client
import json
import time


class DbHttpClient:
    """Cliente HTTP leve para o FuzzyDroneDbServer (Java SQLite na porta 8081)."""

    def __init__(self, host: str = "127.0.0.1", port: int = 8081, timeout: float = 0.5):
        self.host = host
        self.port = int(port)
        self.timeout = float(timeout)
        self._conn = None
        self.latencies_ms = []
        self.ok_count = 0
        self.err_count = 0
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

    def _post_json(self, path: str, payload: dict):
        body = json.dumps(payload).encode("utf-8")
        headers = {"Content-Type": "application/json", "Connection": "keep-alive"}
        t0 = time.perf_counter()
        try:
            conn = self._get_conn()
            conn.request("POST", path, body=body, headers=headers)
            resp = conn.getresponse()
            raw = resp.read()
            dt_ms = (time.perf_counter() - t0) * 1000.0
            if 200 <= resp.status < 300:
                self.ok_count += 1
                self.latencies_ms.append(dt_ms)
                return True, dt_ms, raw.decode("utf-8", errors="ignore")
            self.err_count += 1
            self.last_error = f"HTTP {resp.status}: {raw.decode('utf-8', errors='ignore')}"
            return False, dt_ms, self.last_error
        except Exception as e:
            dt_ms = (time.perf_counter() - t0) * 1000.0
            self.err_count += 1
            self.last_error = str(e)
            self._reset_conn()
            return False, dt_ms, self.last_error

    def post_telemetria(self, data: dict):
        return self._post_json("/telemetria", data)

    def post_comandos(self, data: dict):
        return self._post_json("/comandos", data)

    def get_json(self, path: str):
        try:
            conn = self._get_conn()
            conn.request("GET", path, headers={"Connection": "keep-alive"})
            resp = conn.getresponse()
            raw = resp.read().decode("utf-8", errors="ignore")
            if 200 <= resp.status < 300:
                return True, json.loads(raw)
            return False, {"status": resp.status, "body": raw}
        except Exception as e:
            self._reset_conn()
            return False, {"error": str(e)}

    def get_stats(self) -> dict:
        if self.latencies_ms:
            avg_ms = sum(self.latencies_ms) / len(self.latencies_ms)
            max_ms = max(self.latencies_ms)
            min_ms = min(self.latencies_ms)
        else:
            avg_ms = max_ms = min_ms = 0.0
        return {
            "ok": self.ok_count,
            "err": self.err_count,
            "avg_ms": round(avg_ms, 2),
            "min_ms": round(min_ms, 2),
            "max_ms": round(max_ms, 2),
            "last_error": self.last_error,
        }

    def close(self):
        self._reset_conn()