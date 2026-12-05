#!/usr/bin/env python3
"""
Generic TCP man-in-the-middle relay used to play the role of the
"intermediate person" in the demo: a passive attacker sitting on the
wire between the client and the server.

It does NOT terminate TLS and holds no private key — it just forwards
raw bytes in both directions and writes a copy of every byte it sees
to disk. That copy is exactly what a real eavesdropper (a compromised
router, ISP, or state-level interceptor) collects today under a
"harvest now, decrypt later" strategy: ciphertext it cannot read yet,
kept on the chance a future quantum computer can read it later.

Usage:
    python sniffer.py --listen-port 4444 --target-port 4433 --out harvested
"""
import argparse
import datetime
import os
import socket
import threading

PREVIEW_BYTES = 48


def hexdump_preview(data: bytes) -> str:
    chunk = data[:PREVIEW_BYTES]
    return " ".join(f"{b:02x}" for b in chunk) + (" ..." if len(data) > PREVIEW_BYTES else "")


def pump(src: socket.socket, dst: socket.socket, direction: str, capture_file):
    try:
        while True:
            data = src.recv(4096)
            if not data:
                break
            dst.sendall(data)
            capture_file.write(data)
            capture_file.flush()
            print(f"[{direction}] {len(data)} bytes captured (ciphertext): {hexdump_preview(data)}")
    except (ConnectionResetError, OSError):
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def handle_connection(client_sock, target_host, target_port, out_dir):
    client_addr = client_sock.getpeername()
    timestamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    capture_path = os.path.join(out_dir, f"capture_{timestamp}.bin")
    print(f"\n=== Intercepted new connection from {client_addr} ===")
    print(f"=== Relaying to real server {target_host}:{target_port} ===")
    print(f"=== Writing every captured byte to {capture_path} ===\n")

    server_sock = socket.create_connection((target_host, target_port))

    with open(capture_path, "wb") as capture_file:
        t1 = threading.Thread(
            target=pump, args=(client_sock, server_sock, "client->server", capture_file)
        )
        t2 = threading.Thread(
            target=pump, args=(server_sock, client_sock, "server->client", capture_file)
        )
        t1.start()
        t2.start()
        t1.join()
        t2.join()

    client_sock.close()
    server_sock.close()
    print(f"=== Connection closed. Harvested payload saved at {capture_path} ===")
    print("=== Attacker has ciphertext now. Whether it is EVER readable depends")
    print("=== entirely on whether the key-exchange algorithm survives a future")
    print("=== cryptographically-relevant quantum computer (Shor's algorithm). ===\n")


def main():
    parser = argparse.ArgumentParser(description="Passive TCP eavesdropper / harvester")
    parser.add_argument("--listen-host", default="127.0.0.1")
    parser.add_argument("--listen-port", type=int, default=4444)
    parser.add_argument("--target-host", default="127.0.0.1")
    parser.add_argument("--target-port", type=int, default=4433)
    parser.add_argument("--out", default="harvested")
    args = parser.parse_args()

    os.makedirs(args.out, exist_ok=True)

    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((args.listen_host, args.listen_port))
    listener.listen(5)
    print(f"[eavesdropper] Listening on {args.listen_host}:{args.listen_port}, "
          f"forwarding to {args.target_host}:{args.target_port}")
    print(f"[eavesdropper] Captured raw bytes will be saved under ./{args.out}/\n")

    try:
        while True:
            client_sock, _ = listener.accept()
            handle_connection(client_sock, args.target_host, args.target_port, args.out)
    except KeyboardInterrupt:
        print("\n[eavesdropper] Stopped.")


if __name__ == "__main__":
    main()
