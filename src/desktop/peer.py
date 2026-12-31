"""Linux-only descriptor check. Never read, write or log channel contents."""
import socket
import struct
import sys

with socket.socket(fileno=3) as peer:
    if peer.family != socket.AF_UNIX or peer.type != socket.SOCK_STREAM:
        sys.exit(1)
    credentials = peer.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
    pid, uid, _ = struct.unpack("iII", credentials)
    sys.exit(0 if pid > 0 and uid == int(sys.argv[1]) else 1)
