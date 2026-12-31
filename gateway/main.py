import argparse
import os
import signal
import sys
import time

# Garante que a raiz do monorepo esteja no sys.path
ROOT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if ROOT_DIR not in sys.path:
    sys.path.insert(0, ROOT_DIR)

import gz.transport as gz_transport
from conexoes.drone_para_gateway.gazebo_reader import GazeboTelemetryReader
from conexoes.gateway_para_drone.gazebo_writer import GazeboActuatorWriter
from conexoes.gateway_para_banco.http_client import DbHttpClient
from conexoes.controlador_para_gateway.udp_receiver import ControlCommandReceiver
from conexoes.controle_para_gateway.manual_override import ManualOverrideReceiver


def parse_args():
    parser = argparse.ArgumentParser(description="FuzzyDrone Gateway (Gazebo <-> DB <-> Controlador/Override)")
    parser.add_argument("--mode", choices=["gazebo"], default="gazebo", help="Backend de comunicacao com o drone")
    parser.add_argument("--db-host", default="127.0.0.1", help="Host do FuzzyDroneDbServer")
    parser.add_argument("--db-port", type=int, default=8081, help="Porta HTTP do FuzzyDroneDbServer")
    parser.add_argument("--db-hz", type=float, default=10.0, help="Taxa de gravacao de telemetria/comandos no banco (Hz)")
    parser.add_argument("--loop-hz", type=float, default=50.0, help="Frequencia do loop principal do gateway (Hz)")
    parser.add_argument("--cmd-port", type=int, default=9001, help="Porta UDP para comandos do controlador")
    parser.add_argument("--override-port", type=int, default=9002, help="Porta UDP para override manual")
    parser.add_argument("--serial-port", default="", help="Porta COM do controle DIY ESP32 (opcional)")
    parser.add_argument("--duration", type=float, default=0.0, help="Tempo limite em segundos (0 = infinito)")
    return parser.parse_args()


def main():
    args = parse_args()
    running = True

    def _stop(_sig, _frame):
        nonlocal running
        running = False

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)

    gz_node = gz_transport.Node()
    reader = GazeboTelemetryReader(node=gz_node)
    writer = GazeboActuatorWriter(node=gz_node)
    db_client = DbHttpClient(host=args.db_host, port=args.db_port)
    ctrl_rx = ControlCommandReceiver(port=args.cmd_port)
    manual_rx = ManualOverrideReceiver(udp_port=args.override_port, serial_port=args.serial_port)

    print(
        f"[Gateway] Iniciado (mode={args.mode}, db={args.db_host}:{args.db_port} @ {args.db_hz}Hz, "
        f"cmd_udp={args.cmd_port}, override_udp={args.override_port}, subs={reader.get_subscription_status()})",
        flush=True,
    )

    loop_dt = 1.0 / max(1.0, args.loop_hz)
    db_dt = 1.0 / max(0.5, args.db_hz)
    start_t = time.monotonic()
    last_db_tel_push = 0.0
    last_db_cmd_push = 0.0
    last_logged_cmd_key = None
    last_status_print = start_t
    override_applied_count = 0
    auto_applied_count = 0

    try:
        while running:
            now = time.monotonic()
            if args.duration > 0 and (now - start_t) >= args.duration:
                break

            # 1. Verifica comandos (prioridade absoluta para override manual)
            manual_cmd = manual_rx.get_active_override()
            auto_cmd = ctrl_rx.poll_latest()

            active_cmd = None
            if manual_cmd is not None:
                active_cmd = manual_cmd
                override_applied_count += 1
            elif auto_cmd is not None:
                active_cmd = auto_cmd
                auto_applied_count += 1

            if active_cmd is not None:
                sent = writer.send(
                    thrust=active_cmd["thrust"],
                    elevon_esq=active_cmd["elevon_esq"],
                    elevon_dir=active_cmd["elevon_dir"],
                    leme=active_cmd["leme"],
                )
                cmd_key = (
                    sent["thrust"],
                    sent["elevon_esq"],
                    sent["elevon_dir"],
                    sent["leme"],
                    active_cmd["override_manual"],
                )
                if (cmd_key != last_logged_cmd_key) or ((now - last_db_cmd_push) >= db_dt):
                    sent_log = dict(sent)
                    sent_log["timestamp_ms"] = int(time.time() * 1000)
                    sent_log["override_manual"] = active_cmd["override_manual"]
                    db_client.post_comandos(sent_log)
                    last_logged_cmd_key = cmd_key
                    last_db_cmd_push = now

            # 2. Encaminha telemetria do drone para o banco na taxa configurada
            if (now - last_db_tel_push) >= db_dt and reader.has_data():
                snap, _ = reader.get_snapshot()
                db_client.post_telemetria(snap)
                last_db_tel_push = now

            # 3. Log periodico a cada 2 segundos
            if (now - last_status_print) >= 2.0:
                snap, counts = reader.get_snapshot()
                stats = db_client.get_stats()
                print(
                    f"[Gateway] RX(imu={counts['imu']}, gps={counts['gps']}, odom={counts['odom']}) | "
                    f"CMD(auto={auto_applied_count}, override={override_applied_count}, tx_gz={writer.sent_count}) | "
                    f"DB(ok={stats['ok']}, err={stats['err']}, avg={stats['avg_ms']}ms, max={stats['max_ms']}ms) | "
                    f"Pose(alt={snap['alt']}m, vx={snap['vx']}m/s, v={snap['airspeed']}m/s)",
                    flush=True,
                )
                last_status_print = now

            elapsed = time.monotonic() - now
            if elapsed < loop_dt:
                time.sleep(loop_dt - elapsed)
    finally:
        snap, counts = reader.get_snapshot()
        stats = db_client.get_stats()
        print(
            f"[Gateway] FINAL_SUMMARY: RX_imu={counts['imu']} RX_gps={counts['gps']} RX_odom={counts['odom']} "
            f"CMD_auto={auto_applied_count} CMD_override={override_applied_count} TX_gz={writer.sent_count} "
            f"DB_ok={stats['ok']} DB_err={stats['err']} DB_avg_ms={stats['avg_ms']} DB_max_ms={stats['max_ms']} "
            f"LAST_ALT={snap['alt']} LAST_VX={snap['vx']} LAST_V={snap['airspeed']}",
            flush=True,
        )
        ctrl_rx.close()
        manual_rx.close()
        db_client.close()


if __name__ == "__main__":
    main()