import json
import socket
import time

try:
    import serial
except Exception:
    serial = None


class ManualOverrideReceiver:
    """
    Canal prioritario de override manual (sempre ativo no simulador e no drone real).
    Aceita pacotes JSON via UDP local (porta 9002) e/ou linha JSON/CSV via USB Serial (ESP32 DIY).
    """

    def __init__(
        self,
        udp_host: str = "127.0.0.1",
        udp_port: int = 9002,
        serial_port: str = "",
        baudrate: int = 115200,
        timeout_sec: float = 0.5,
    ):
        self.timeout_sec = float(timeout_sec)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind((udp_host, int(udp_port)))
        self.sock.setblocking(False)

        self.ser = None
        if serial_port and serial is not None:
            try:
                self.ser = serial.Serial(serial_port, baudrate=baudrate, timeout=0)
            except Exception as e:
                print(f"[ManualOverride] Aviso: nao foi possivel abrir porta serial {serial_port}: {e}")

        self.rx_count = 0
        self.last_cmd = None
        self.last_rx_time = 0.0

    def _parse_line(self, text: str):
        text = text.strip()
        if not text:
            return None
        if text.startswith("{"):
            data = json.loads(text)
            return {
                "thrust": float(data.get("thrust", 0.0)),
                "elevon_esq": float(data.get("elevon_esq", 0.0)),
                "elevon_dir": float(data.get("elevon_dir", 0.0)),
                "leme": float(data.get("leme", 0.0)),
                "override_manual": int(data.get("override_manual", 1)),
                "timestamp_ms": int(data.get("timestamp_ms", int(time.time() * 1000))),
            }
        # Formato CSV simples do ESP32: override,thrust,elevon_esq,elevon_dir,leme
        parts = text.split(",")
        if len(parts) == 5:
            return {
                "override_manual": int(float(parts[0])),
                "thrust": float(parts[1]),
                "elevon_esq": float(parts[2]),
                "elevon_dir": float(parts[3]),
                "leme": float(parts[4]),
                "timestamp_ms": int(time.time() * 1000),
            }
        return None

    def poll(self):
        """Atualiza estado de override manual a partir do UDP e da porta Serial (se ativa)."""
        while True:
            try:
                raw, _ = self.sock.recvfrom(4096)
                parsed = self._parse_line(raw.decode("utf-8", errors="ignore"))
                if parsed is not None:
                    self.rx_count += 1
                    self.last_cmd = parsed
                    self.last_rx_time = time.monotonic()
            except BlockingIOError:
                break
            except Exception:
                continue

        if self.ser is not None and self.ser.in_waiting > 0:
            try:
                while self.ser.in_waiting > 0:
                    line = self.ser.readline().decode("utf-8", errors="ignore")
                    parsed = self._parse_line(line)
                    if parsed is not None:
                        self.rx_count += 1
                        self.last_cmd = parsed
                        self.last_rx_time = time.monotonic()
            except Exception:
                pass

    def get_active_override(self):
        """Retorna o comando manual se o override estiver ativo e recente; senao None."""
        self.poll()
        if self.last_cmd is None:
            return None
        if self.last_cmd.get("override_manual", 0) != 1:
            return None
        if (time.monotonic() - self.last_rx_time) > self.timeout_sec:
            return None
        return dict(self.last_cmd)

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass
        if self.ser is not None:
            try:
                self.ser.close()
            except Exception:
                pass