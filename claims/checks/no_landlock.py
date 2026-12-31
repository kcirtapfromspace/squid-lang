"""Starts a program for which the kernel has no Landlock: a filter answers its three calls as an old kernel would. Linux only."""
import ctypes, os, struct, sys

ENOSYS, ALLOW, ERRNO = 38, 0x7FFF0000, 0x00050000
# Load the number of the call; 444, 445 and 446 do not exist; everything else is as before.
code = [(0x20, 0, 0, 0), (0x35, 0, 2, 444), (0x25, 1, 0, 446), (0x06, 0, 0, ERRNO | ENOSYS), (0x06, 0, 0, ALLOW)]
steps = ctypes.create_string_buffer(b"".join(struct.pack("HBBI", *c) for c in code))


class Program(ctypes.Structure): _fields_ = [("len", ctypes.c_ushort), ("filter", ctypes.c_void_p)]


libc = ctypes.CDLL(None, use_errno=True)
program = Program(len(code), ctypes.addressof(steps))
if libc.prctl(38, 1, 0, 0, 0) or libc.prctl(22, 2, ctypes.byref(program), 0, 0): sys.exit(f"no filter: {os.strerror(ctypes.get_errno())}")
os.execvp(sys.argv[1], sys.argv[1:])
