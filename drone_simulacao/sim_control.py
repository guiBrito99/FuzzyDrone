import argparse
import sys
import gz.transport as gz_transport
from gz.msgs.boolean_pb2 import Boolean
from gz.msgs.world_control_pb2 import WorldControl


def set_gazebo_pause(world: str, pause: bool, timeout_ms: int = 3000):
    node = gz_transport.Node()
    service = f"/world/{world}/control"
    req = WorldControl()
    req.pause = bool(pause)

    ok, rep = node.request(service, req, WorldControl, Boolean, int(timeout_ms))
    success = bool(ok and rep is not None and getattr(rep, "data", False))
    return success, ok, rep


def main():
    parser = argparse.ArgumentParser(description="Controla play/pause do Gazebo Sim via gz.transport")
    parser.add_argument("--world", default="campo_voo", help="Nome do mundo no SDF (padrao: campo_voo)")
    parser.add_argument("--action", choices=["play", "pause"], required=True, help="Acao desejada")
    parser.add_argument("--timeout", type=int, default=3000, help="Timeout em ms")
    args = parser.parse_args()

    pause_flag = (args.action == "pause")
    success, ok, rep = set_gazebo_pause(args.world, pause_flag, args.timeout)
    if success:
        estado = "PAUSADA" if pause_flag else "RODANDO"
        print(f"[SimControl] OK: simulacao '{args.world}' agora esta {estado}.")
        sys.exit(0)
    else:
        print(f"[SimControl] ERRO: falha ao enviar action={args.action} para /world/{args.world}/control (ok={ok}, rep={rep}).")
        sys.exit(1)


if __name__ == "__main__":
    main()