import http.client
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class MissionHttpReceiver:
    """
    Recebe coordenadas de circuito orbital enviadas pela IHM web (Mapa -> Controlador)
    via HTTP local (POST /missao) em uma thread dedicada com CORS habilitado.
    """

    def __init__(self, host: str = "127.0.0.1", port: int = 8082):
        self.host = host
        self.port = int(port)
        self._lock = threading.Lock()
        self._mission = None
        self.rx_count = 0
        self._server = None
        self._thread = None

    def start(self):
        receiver = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                # Silencia logs verbosos de cada requisicao HTTP no terminal do controlador
                pass

            def _send_json(self, status: int, payload: dict):
                raw = json.dumps(payload).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Access-Control-Allow-Origin", "*")
                self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
                self.send_header("Access-Control-Allow-Headers", "Content-Type")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def do_OPTIONS(self):
                self.send_response(204)
                self.send_header("Access-Control-Allow-Origin", "*")
                self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
                self.send_header("Access-Control-Allow-Headers", "Content-Type")
                self.end_headers()

            def do_GET(self):
                if self.path == "/health":
                    m = receiver.get_mission()
                    self._send_json(
                        200,
                        {
                            "status": "ok",
                            "module": "controlador",
                            "has_mission": m is not None,
                            "rx_count": receiver.rx_count,
                        },
                    )
                    return

                if self.path == "/missao":
                    m = receiver.get_mission()
                    if m is None:
                        self._send_json(404, {"ok": False, "error": "no_mission_yet"})
                    else:
                        self._send_json(200, m)
                    return

                self._send_json(404, {"ok": False, "error": "not_found"})

            def do_POST(self):
                if self.path != "/missao":
                    self._send_json(404, {"ok": False, "error": "not_found"})
                    return
                try:
                    length = int(self.headers.get("Content-Length", "0"))
                    raw = self.rfile.read(length).decode("utf-8", errors="ignore")
                    data = json.loads(raw) if raw.strip() else {}
                    mission = {
                        "timestamp_ms": int(data.get("timestamp_ms", int(time.time() * 1000))),
                        "centro_lat": float(data["centro_lat"]),
                        "centro_lon": float(data["centro_lon"]),
                        "raio_m": float(data.get("raio_m", 80.0)),
                        "alt_alvo_m": float(data.get("alt_alvo_m", 40.0)),
                        "sentido": str(data.get("sentido", "CW")).upper(),
                    }
                    if mission["sentido"] not in ("CW", "CCW"):
                        mission["sentido"] = "CW"

                    receiver.set_mission(mission)
                    print(
                        f"[Mapa->Controlador] Nova missao recebida: centro=({mission['centro_lat']:.6f}, "
                        f"{mission['centro_lon']:.6f}), raio={mission['raio_m']}m, alt={mission['alt_alvo_m']}m, "
                        f"sentido={mission['sentido']}",
                        flush=True,
                    )
                    self._send_json(200, {"ok": True, "mission": mission})
                except Exception as e:
                    self._send_json(400, {"ok": False, "error": str(e)})

        self._server = ThreadingHTTPServer((self.host, self.port), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    def set_mission(self, mission: dict):
        with self._lock:
            self._mission = dict(mission)
            self.rx_count += 1

    def get_mission(self):
        with self._lock:
            return dict(self._mission) if self._mission is not None else None

    def stop(self):
        if self._server is not None:
            try:
                self._server.shutdown()
                self._server.server_close()
            except Exception:
                pass
            self._server = None


def send_mission_http(
    centro_lat: float,
    centro_lon: float,
    raio_m: float = 80.0,
    alt_alvo_m: float = 40.0,
    sentido: str = "CW",
    host: str = "127.0.0.1",
    port: int = 8082,
    timeout: float = 1.5,
):
    """Helper Python para enviar coordenadas de orbita ao controlador."""
    payload = {
        "timestamp_ms": int(time.time() * 1000),
        "centro_lat": float(centro_lat),
        "centro_lon": float(centro_lon),
        "raio_m": float(raio_m),
        "alt_alvo_m": float(alt_alvo_m),
        "sentido": str(sentido).upper(),
    }
    conn = http.client.HTTPConnection(host, int(port), timeout=timeout)
    try:
        body = json.dumps(payload).encode("utf-8")
        conn.request("POST", "/missao", body=body, headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        raw = resp.read().decode("utf-8", errors="ignore")
        return resp.status, raw
    finally:
        conn.close()