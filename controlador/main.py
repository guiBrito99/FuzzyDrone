import argparse
import os
import signal
import sys
import time

ROOT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if ROOT_DIR not in sys.path:
    sys.path.insert(0, ROOT_DIR)

from conexoes.banco_para_controlador.db_reader import DbTelemetryReader
from conexoes.controlador_para_gateway.udp_receiver import send_control_command_udp
from conexoes.mapa_para_controlador.mission_receiver import MissionHttpReceiver
from controlador.fuzzy_velocidade import FuzzyVelocidadeController


def parse_args():
    parser = argparse.ArgumentParser(description="FuzzyDrone Controlador V1 (avanco longitudinal + receptor de missao)")
    parser.add_argument("--target-speed", type=float, default=8.0, help="Velocidade alvo vx em m/s (padrao: 8.0)")
    parser.add_argument("--loop-hz", type=float, default=20.0, help="Frequencia do loop de controle em Hz (padrao: 20.0)")
    parser.add_argument("--db-host", default="127.0.0.1", help="Host do FuzzyDroneDbServer")
    parser.add_argument("--db-port", type=int, default=8081, help="Porta HTTP do FuzzyDroneDbServer")
    parser.add_argument("--gw-host", default="127.0.0.1", help="Host UDP do Gateway")
    parser.add_argument("--gw-port", type=int, default=9001, help="Porta UDP do Gateway")
    parser.add_argument("--mission-port", type=int, default=8082, help="Porta HTTP para receber circuito do Mapa")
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

    db_reader = DbTelemetryReader(host=args.db_host, port=args.db_port)
    fuzzy_vel = FuzzyVelocidadeController()
    mission_rx = MissionHttpReceiver(host="127.0.0.1", port=args.mission_port)
    mission_rx.start()

    print(
        f"[Controlador V1] Iniciado (modo=somente_frente, target_vx={args.target_speed}m/s, "
        f"loop={args.loop_hz}Hz, db={args.db_host}:{args.db_port}, gw_udp={args.gw_host}:{args.gw_port}, "
        f"mission_http=127.0.0.1:{args.mission_port})",
        flush=True,
    )

    loop_dt = 1.0 / max(1.0, args.loop_hz)
    start_t = time.monotonic()
    last_print = start_t
    tx_count = 0
    fuzzy_times_ms = []
    last_vx = 0.0
    max_vx = 0.0
    last_alt = 0.0
    last_thrust = 0.0

    try:
        while running:
            now = time.monotonic()
            if args.duration > 0 and (now - start_t) >= args.duration:
                break

            ok, tel, _ = db_reader.get_latest_telemetry()
            if ok and tel is not None:
                vx = float(tel.get("vx", 0.0))
                alt = float(tel.get("alt", 0.0))

                t0 = time.perf_counter()
                thrust = fuzzy_vel.compute(args.target_speed, vx)
                fuzzy_ms = (time.perf_counter() - t0) * 1000.0
                fuzzy_times_ms.append(fuzzy_ms)

                # V1 parsimoniosa: apenas empuxo frontal (superficies neutras)
                send_control_command_udp(
                    thrust=thrust,
                    elevon_esq=0.0,
                    elevon_dir=0.0,
                    leme=0.0,
                    override_manual=0,
                    host=args.gw_host,
                    port=args.gw_port,
                )
                tx_count += 1
                last_vx = vx
                if vx > max_vx:
                    max_vx = vx
                last_alt = alt
                last_thrust = thrust

            if (now - last_print) >= 1.5:
                db_st = db_reader.get_stats()
                f_avg = round(sum(fuzzy_times_ms) / len(fuzzy_times_ms), 2) if fuzzy_times_ms else 0.0
                f_max = round(max(fuzzy_times_ms), 2) if fuzzy_times_ms else 0.0
                m = mission_rx.get_mission()
                m_str = f"R={m['raio_m']}m/{m['sentido']}" if m else "nenhuma"
                print(
                    f"[Controlador V1] vx={last_vx:.2f}/{args.target_speed:.2f} m/s | "
                    f"thrust={last_thrust:.2f} N | alt={last_alt:.2f} m | missao={m_str} | "
                    f"DB_get(ok={db_st['ok']}, avg={db_st['avg_ms']}ms) | Fuzzy(avg={f_avg}ms, max={f_max}ms)",
                    flush=True,
                )
                last_print = now

            elapsed = time.monotonic() - now
            if elapsed < loop_dt:
                time.sleep(loop_dt - elapsed)
    finally:
        db_st = db_reader.get_stats()
        f_avg = round(sum(fuzzy_times_ms) / len(fuzzy_times_ms), 2) if fuzzy_times_ms else 0.0
        f_max = round(max(fuzzy_times_ms), 2) if fuzzy_times_ms else 0.0
        print(
            f"[Controlador V1] FINAL_SUMMARY: TX_udp={tx_count} TARGET_VX={args.target_speed} "
            f"LAST_VX={last_vx:.3f} MAX_VX={max_vx:.3f} LAST_THRUST={last_thrust:.3f} LAST_ALT={last_alt:.3f} "
            f"MISSIONS_RX={mission_rx.rx_count} DB_get_ok={db_st['ok']} DB_get_err={db_st['err']} "
            f"DB_get_avg_ms={db_st['avg_ms']} FUZZY_avg_ms={f_avg} FUZZY_max_ms={f_max}",
            flush=True,
        )
        mission_rx.stop()
        db_reader.close()


if __name__ == "__main__":
    main()