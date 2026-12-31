import argparse
import functools
import os
import webbrowser
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass


def main():
    parser = argparse.ArgumentParser(description="Servidor Web Local da IHM FuzzyDrone (Mapa)")
    parser.add_argument("--host", default="127.0.0.1", help="Host de bind (padrao: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8080, help="Porta HTTP local (padrao: 8080)")
    parser.add_argument("--open-browser", action="store_true", help="Abre a pagina no navegador padrao")
    args = parser.parse_args()

    mapa_dir = os.path.dirname(os.path.abspath(__file__))
    handler = functools.partial(QuietHandler, directory=mapa_dir)
    server = ThreadingHTTPServer((args.host, args.port), handler)

    url = f"http://{args.host}:{args.port}/"
    print(f"[Mapa IHM] Servindo {mapa_dir} em {url}", flush=True)

    if args.open_browser:
        try:
            webbrowser.open(url)
        except Exception:
            pass

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        print("[Mapa IHM] Encerrado.", flush=True)


if __name__ == "__main__":
    main()