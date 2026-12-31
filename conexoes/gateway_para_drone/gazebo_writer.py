import gz.transport as gz_transport
from gz.msgs.double_pb2 import Double


def clamp(val: float, low: float, high: float) -> float:
    return max(low, min(high, float(val)))


class GazeboActuatorWriter:
    """Publica comandos dos 4 atuadores (1 motor + 2 elevons + 1 leme) no Gazebo."""

    def __init__(
        self,
        node=None,
        thrust_topic: str = "/model/asa_delta_simples/joint/helice_joint/cmd_thrust",
        elevon_esq_topic: str = "/fuzzydrone/cmd/elevon_esq",
        elevon_dir_topic: str = "/fuzzydrone/cmd/elevon_dir",
        leme_topic: str = "/fuzzydrone/cmd/leme",
    ):
        self.node = node if node is not None else gz_transport.Node()
        self.pub_thrust = self.node.advertise(thrust_topic, Double)
        self.pub_elevon_esq = self.node.advertise(elevon_esq_topic, Double)
        self.pub_elevon_dir = self.node.advertise(elevon_dir_topic, Double)
        self.pub_leme = self.node.advertise(leme_topic, Double)
        self.sent_count = 0

    def send(self, thrust: float, elevon_esq: float, elevon_dir: float, leme: float):
        t_val = clamp(thrust, 0.0, 12.0)
        el_val = clamp(elevon_esq, -0.52, 0.52)
        er_val = clamp(elevon_dir, -0.52, 0.52)
        lm_val = clamp(leme, -0.52, 0.52)

        msg_t = Double()
        msg_t.data = t_val
        self.pub_thrust.publish(msg_t)

        msg_el = Double()
        msg_el.data = el_val
        self.pub_elevon_esq.publish(msg_el)

        msg_er = Double()
        msg_er.data = er_val
        self.pub_elevon_dir.publish(msg_er)

        msg_lm = Double()
        msg_lm.data = lm_val
        self.pub_leme.publish(msg_lm)

        self.sent_count += 1
        return {
            "thrust": round(t_val, 4),
            "elevon_esq": round(el_val, 4),
            "elevon_dir": round(er_val, 4),
            "leme": round(lm_val, 4),
        }