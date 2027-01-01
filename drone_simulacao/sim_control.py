import argparse, sys, time
import gz.transport as gz_t
from gz.msgs.boolean_pb2 import Boolean
from gz.msgs.cameratrack_pb2 import CameraTrack
from gz.msgs.gui_camera_pb2 import GUICamera
from gz.msgs.pose_pb2 import Pose
from gz.msgs.world_control_pb2 import WorldControl

def set_pause(world, pause, timeout_ms=3000):
    node = gz_t.Node()
    req = WorldControl()
    req.pause = bool(pause)
    ok, rep = node.request(f"/world/{world}/control", req, WorldControl, Boolean, int(timeout_ms))
    return bool(ok and rep is not None and getattr(rep, "data", False)), ok, rep

def set_follow(target, offset, mode_name="FOLLOW", pgain=0.5, track_pgain=0.6, retries=16, inspect=False):
    node = gz_t.Node()
    for _ in range(max(1, int(retries))):
        topics = node.topic_list()
        if "/gui/track" in topics:
            break
        time.sleep(0.5)

    enums = {ed.name: {v.name: v.number for v in ed.values} for ed in CameraTrack.DESCRIPTOR.enum_types}
    if inspect:
        print("CameraTrack fields:", [f.name for f in CameraTrack.DESCRIPTOR.fields])
        print("CameraTrack enums: ", enums)
        print("GUICamera fields:  ", [f.name for f in GUICamera.DESCRIPTOR.fields])

    st = {"tracked": None, "cam": None}
    node.subscribe(CameraTrack, "/gui/currently_tracked", lambda m: st.__setitem__("tracked", str(m).replace("\n", " ").strip()))
    node.subscribe(Pose, "/gui/camera/pose", lambda m: st.__setitem__("cam", (round(m.position.x,3), round(m.position.y,3), round(m.position.z,3))))

    pub = node.advertise("/gui/track", CameraTrack)
    time.sleep(0.8)

    mode_val = 2
    for d in enums.values():
        if mode_name.upper() in d:
            mode_val = d[mode_name.upper()]

    msg = CameraTrack()
    msg.track_mode = int(mode_val)
    msg.follow_target.name = target
    msg.track_target.name = target
    msg.follow_offset.x, msg.follow_offset.y, msg.follow_offset.z = [float(v) for v in offset]
    msg.follow_pgain = float(pgain)
    msg.track_pgain = float(track_pgain)

    for _ in range(4):
        pub.publish(msg)
        time.sleep(0.3)
        if st["tracked"] and target in st["tracked"]:
            break

    time.sleep(0.4)
    return True, f"mode={mode_name}({mode_val}), target={target}, offset={tuple(offset)}, tracked={st['tracked']!r}, cam={st['cam']}"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--world", default="campo_voo")
    ap.add_argument("--action", choices=["play", "pause", "follow"], required=True)
    ap.add_argument("--target", default="asa_delta_simples")
    ap.add_argument("--offset", nargs=3, type=float, default=[-2.4, 0.0, 0.65])
    ap.add_argument("--mode", default="FOLLOW")
    ap.add_argument("--pgain", type=float, default=0.5)
    ap.add_argument("--track-pgain", type=float, default=0.6)
    ap.add_argument("--timeout", type=int, default=3000)
    ap.add_argument("--retries", type=int, default=16)
    ap.add_argument("--inspect", action="store_true")
    a = ap.parse_args()
    if a.action in ("play", "pause"):
        ok_all, ok, rep = set_pause(a.world, a.action == "pause", a.timeout)
        print(f"[SimControl] {'OK' if ok_all else 'ERROR'}: action={a.action} (ok={ok}, rep={rep})")
        sys.exit(0 if ok_all else 1)
    ok_all, detail = set_follow(a.target, a.offset, a.mode, a.pgain, a.track_pgain, a.retries, a.inspect)
    print(f"[SimControl] {'OK' if ok_all else 'ERROR'}: {detail}")
    sys.exit(0 if ok_all else 1)

if __name__ == "__main__":
    main()