import json
import socket
import time


class ControlCommandReceiver:
    """Recebe comandos de atuadores vindos do controlador via UDP local (baixa latencia)."""

    def __init__(self, host: str = "127.0.0.1", port: int = 9001):
        self.host = host
        self.port = int(port)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind((self.host, self.port))
        self.sock.setblocking(False)
        self.rx_count = 0
        self.last_cmd = None
        self.last_rx_time = 0.0

    def poll_latest(self):
        """Drena a fila UDP e retorna o comando mais recente recebido (ou None)."""
        latest = None
        while True:
            try:
                raw, _ = self.sock.recvfrom(4096)
                data = json.loads(raw.decode("utf-8"))
                latest = {
                    "thrust": float(data.get("thrust", 0.0)),
                    "elevon_esq": float(data.get("elevon_esq", 0.0)),
                    "elevon_dir": float(data.get("elevon_dir", 0.0)),
                    "leme": float(data.get("leme", 0.0)),
                    "override_manual": int(data.get("override_manual", 0)),
                    "timestamp_ms": int(data.get("timestamp_ms", int(time.time() * 1000))),
                }
                self.rx_count += 1
                self.last_cmd = latest
                self.last_rx_time = time.monotonic()
            except BlockingIOError:
                break
            except Exception:
                continue
        return latest

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass


def send_control_command_udp(
    thrust: float,
    elevon_esq: float,
    elevon_dir: float,
    leme: float,
    override_manual: int = 0,
    host: str = "127.0.0.1",
    port: int = 9001,
):
    """Helper reutilizavel pelo modulo controlador para enviar comandos ao gateway."""
    payload = {
        "timestamp_ms": int(time.time() * 1000),
        "thrust": float(thrust),
        "elevon_esq": float(elevon_esq),
        "elevon_dir": float(elevon_dir),
        "leme": float(leme),
        "override_manual": int(override_manual),
    }
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.sendto(json.dumps(payload).encode("utf-8"), (host, int(port)))
    finally:
        sock.close()