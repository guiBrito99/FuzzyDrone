import math
import threading
import time
import gz.transport as gz_transport
from gz.msgs.imu_pb2 import IMU
from gz.msgs.navsat_pb2 import NavSat
from gz.msgs.odometry_pb2 import Odometry


def quat_to_euler(qx: float, qy: float, qz: float, qw: float):
    """Converte quaternion (x, y, z, w) para (roll, pitch, yaw) em radianos."""
    sinr_cosp = 2.0 * (qw * qx + qy * qz)
    cosr_cosp = 1.0 - 2.0 * (qx * qx + qy * qy)
    roll = math.atan2(sinr_cosp, cosr_cosp)

    sinp = 2.0 * (qw * qy - qz * qx)
    if abs(sinp) >= 1.0:
        pitch = math.copysign(math.pi / 2.0, sinp)
    else:
        pitch = math.asin(sinp)

    siny_cosp = 2.0 * (qw * qz + qx * qy)
    cosy_cosp = 1.0 - 2.0 * (qy * qy + qz * qz)
    yaw = math.atan2(siny_cosp, cosy_cosp)
    return roll, pitch, yaw


class GazeboTelemetryReader:
    """Assina IMU, GPS (NavSat) e Odometry no Gazebo Transport."""

    def __init__(
        self,
        node=None,
        imu_topic: str = "/fuzzydrone/imu",
        gps_topic: str = "/fuzzydrone/gps",
        odom_topic: str = "/fuzzydrone/odometry",
    ):
        self.node = node if node is not None else gz_transport.Node()
        self.imu_topic = imu_topic
        self.gps_topic = gps_topic
        self.odom_topic = odom_topic

        self._lock = threading.Lock()
        self._state = {
            "timestamp_ms": 0,
            "lat": 0.0,
            "lon": 0.0,
            "alt": 0.0,
            "roll": 0.0,
            "pitch": 0.0,
            "yaw": 0.0,
            "vx": 0.0,
            "vy": 0.0,
            "vz": 0.0,
            "airspeed": 0.0,
            "fonte": "gazebo",
        }
        self._counts = {"imu": 0, "gps": 0, "odom": 0}
        self._sub_status = {}

        self._sub_status["imu"] = bool(self.node.subscribe(IMU, self.imu_topic, self._on_imu))
        self._sub_status["gps"] = bool(self.node.subscribe(NavSat, self.gps_topic, self._on_gps))
        self._sub_status["odom"] = bool(self.node.subscribe(Odometry, self.odom_topic, self._on_odom))

    def _on_imu(self, msg):
        q = msg.orientation
        roll, pitch, yaw = quat_to_euler(q.x, q.y, q.z, q.w)
        now_ms = int(time.time() * 1000)
        with self._lock:
            self._state["roll"] = round(roll, 6)
            self._state["pitch"] = round(pitch, 6)
            self._state["yaw"] = round(yaw, 6)
            self._state["timestamp_ms"] = now_ms
            self._counts["imu"] += 1

    def _on_gps(self, msg):
        now_ms = int(time.time() * 1000)
        with self._lock:
            self._state["lat"] = round(float(msg.latitude_deg), 7)
            self._state["lon"] = round(float(msg.longitude_deg), 7)
            self._state["alt"] = round(float(msg.altitude), 3)
            self._state["timestamp_ms"] = now_ms
            self._counts["gps"] += 1

    def _on_odom(self, msg):
        lin = msg.twist.linear
        vx = float(lin.x)
        vy = float(lin.y)
        vz = float(lin.z)
        airspeed = math.sqrt(vx * vx + vy * vy + vz * vz)
        now_ms = int(time.time() * 1000)
        with self._lock:
            self._state["vx"] = round(vx, 4)
            self._state["vy"] = round(vy, 4)
            self._state["vz"] = round(vz, 4)
            self._state["airspeed"] = round(airspeed, 4)
            # Se o GPS ainda nao publicou altitude, usa z da odometria como referencia local
            if self._counts["gps"] == 0:
                self._state["alt"] = round(float(msg.pose.position.z), 3)
            self._state["timestamp_ms"] = now_ms
            self._counts["odom"] += 1

    def get_snapshot(self):
        with self._lock:
            return dict(self._state), dict(self._counts)

    def get_subscription_status(self):
        return dict(self._sub_status)

    def has_data(self) -> bool:
        with self._lock:
            return (self._counts["imu"] + self._counts["gps"] + self._counts["odom"]) > 0