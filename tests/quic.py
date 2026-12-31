"""A client of QUIC that does exactly what it is told, for http3.py: OpenSSL's, called from here. Everything on top of it is up to the test."""
import ctypes
import ctypes.util
import glob
import os
import select
import socket
import sys
import time

STREAM = 3
READ_CLOSED, WANT_READ, WANT_WRITE = 6, 2, 3


class Time(ctypes.Structure): _fields_ = [("s", ctypes.c_long), ("us", ctypes.c_int if sys.platform == "darwin" else ctypes.c_long)]
class Code(ctypes.Structure): _fields_ = [("code", ctypes.c_uint64), ("reason", ctypes.c_char_p)]
class Closed(ctypes.Structure): _fields_ = [("code", ctypes.c_uint64), ("frame", ctypes.c_uint64), ("reason", ctypes.c_char_p), ("length", ctypes.c_size_t), ("flags", ctypes.c_uint32)]


def _library():
    """OpenSSL 3.5 or newer, or None."""
    names = [*glob.glob("/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib"), *glob.glob("/usr/local/opt/openssl@3/lib/libssl.3.dylib")] if sys.platform == "darwin" else ["libssl.so.3", "libssl.so.4"]
    for name in names:
        try:
            lib = ctypes.PyDLL(name)  # No call waits, and to let go of Python's lock for each would take longer than all of them.
            lib.SSL_new_listener
        except (OSError, AttributeError):
            continue
        p, i, u, z, q = ctypes.c_void_p, ctypes.c_int, ctypes.c_uint32, ctypes.c_size_t, ctypes.c_uint64
        for f, result, *args in [
            ("OSSL_QUIC_client_method", p), ("SSL_CTX_new", p, p), ("SSL_CTX_load_verify_locations", i, p, ctypes.c_char_p, p), ("SSL_CTX_set_verify", None, p, i, p),
            ("SSL_new", p, p), ("SSL_free", None, p), ("SSL_set_fd", i, p, i), ("SSL_set1_initial_peer_addr", i, p, p), ("SSL_ctrl", ctypes.c_long, p, i, ctypes.c_long, p), ("SSL_set1_host", i, p, ctypes.c_char_p),
            ("SSL_set_alpn_protos", i, p, ctypes.c_char_p, i), ("SSL_set_blocking_mode", i, p, i), ("SSL_set_default_stream_mode", i, p, u), ("SSL_set_incoming_stream_policy", i, p, i, q),
            ("SSL_connect", i, p), ("SSL_get_error", i, p, i), ("SSL_new_stream", p, p, q), ("SSL_accept_stream", p, p, q), ("SSL_get_stream_id", q, p),
            ("SSL_write_ex2", i, p, ctypes.c_char_p, z, q, ctypes.POINTER(z)), ("SSL_read_ex", i, p, p, z, ctypes.POINTER(z)), ("SSL_get_stream_write_state", i, p), ("SSL_get_value_uint", i, p, u, u, ctypes.POINTER(q)),
            ("SSL_get_stream_read_error_code", i, p, ctypes.POINTER(q)), ("SSL_get_stream_write_error_code", i, p, ctypes.POINTER(q)), ("SSL_stream_conclude", i, p, q), ("SSL_stream_reset", i, p, ctypes.POINTER(Code), z),
            ("SSL_handle_events", i, p), ("SSL_get_event_timeout", i, p, ctypes.POINTER(Time), ctypes.POINTER(i)), ("SSL_get_conn_close_info", i, p, ctypes.POINTER(Closed), z),
            ("SSL_shutdown_ex", i, p, q, ctypes.POINTER(Code), z), ("SSL_get1_peer_certificate", p, p), ("X509_get_subject_name", p, p), ("X509_NAME_oneline", ctypes.c_char_p, p, p, i), ("X509_free", None, p), ("SSL_get_shutdown", i, p),
            ("ERR_clear_error", None), ("ERR_error_string", ctypes.c_char_p, ctypes.c_ulong, p), ("ERR_peek_error", ctypes.c_ulong), ("BIO_ADDR_new", p), ("BIO_ADDR_free", None, p), ("BIO_ADDR_rawmake", i, p, i, p, z, ctypes.c_ushort),
        ]:
            function = getattr(lib, f)
            function.restype, function.argtypes = result, args
        # The clock on the wall goes back by a microsecond now and then on macOS, and OpenSSL ends a connection for that. As in quic.c.
        lib.clock = getattr(lib, "ossl_quic_set_override_now_cb", None) if sys.platform == "darwin" else None
        if lib.clock: lib.clock.argtypes = [p, p, p]
        return lib
    return None


lib = _library()


class Gone(Exception):
    """The connection is over, with this code, or None if that came from QUIC itself."""


class Quic:
    def __init__(self, port, ca, alpn=b"h3", timeout=10, receive=None, tries=None, host=b"server.test"):
        self.timeout, self.streams, self.fresh = timeout, {}, True
        # What came for each stream, how it ended ("end", or the code of the reset), and with what code the server does not want ours.
        self.data, self.ends, self.stopped, self.waiting = {}, {}, {}, {}
        self.said = set()  # What we have sent to the end.
        self.unread = set()  # What we leave where it is, so that the server gets no more room for it.
        self.ctx = lib.SSL_CTX_new(lib.OSSL_QUIC_client_method())
        assert lib.SSL_CTX_load_verify_locations(self.ctx, str(ca).encode(), None)
        lib.SSL_CTX_set_verify(self.ctx, 1, None)
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, receive or 4000000)
        self.s.setblocking(False)
        self.ssl = lib.SSL_new(self.ctx)
        # CLOCK_MONOTONIC_RAW is 4.
        if lib.clock: lib.clock(self.ssl, ctypes.cast(ctypes.CDLL(None).clock_gettime_nsec_np, ctypes.c_void_p), 4)
        assert lib.SSL_set_fd(self.ssl, self.s.fileno())
        to = lib.BIO_ADDR_new()
        assert lib.BIO_ADDR_rawmake(to, socket.AF_INET, socket.inet_aton("127.0.0.1"), 4, socket.htons(port)) and lib.SSL_set1_initial_peer_addr(self.ssl, to)
        lib.BIO_ADDR_free(to)
        lib.SSL_ctrl(self.ssl, 33, 1 | 2, None)
        lib.SSL_ctrl(self.ssl, 55, 0, host)
        lib.SSL_set1_host(self.ssl, host)
        names = bytes([len(alpn)]) + alpn
        lib.SSL_set_alpn_protos(self.ssl, names, len(names))
        lib.SSL_set_blocking_mode(self.ssl, 0)
        lib.SSL_set_default_stream_mode(self.ssl, 0)
        lib.SSL_set_incoming_stream_policy(self.ssl, 1, 0)
        self.buffer = ctypes.create_string_buffer(65536)
        end = time.monotonic() + (tries or timeout)
        while True:
            lib.ERR_clear_error()
            r = lib.SSL_connect(self.ssl)
            if r == 1: break
            if lib.SSL_get_error(self.ssl, r) not in (WANT_READ, WANT_WRITE):
                code, self.failed = self.closed(), lib.ERR_error_string(lib.ERR_peek_error(), None)
                self.free()
                raise Gone(code)
            if time.monotonic() > end:
                self.free()
                raise AssertionError("no handshake")
            self.wait(0.1)

    def __enter__(self): return self
    def __exit__(self, *_): self.free()

    def free(self):
        """Nothing is said to the server."""
        for s in self.streams.values(): lib.SSL_free(s)
        if self.ssl: lib.SSL_free(self.ssl)
        self.streams, self.ssl = {}, None
        self.s.close()

    def close(self, code=0x100):
        lib.SSL_shutdown_ex(self.ssl, 1 | 2 | 4, ctypes.byref(Code(code, None)), ctypes.sizeof(Code))
        lib.SSL_handle_events(self.ssl)

    def closed(self):
        info = Closed()
        if not lib.SSL_get_conn_close_info(self.ssl, ctypes.byref(info), ctypes.sizeof(info)): return None
        self.why = info.flags, info.code, info.frame, info.reason
        return None if info.flags & 2 else info.code

    def shown(self):
        """Whom the server's certificate is for."""
        x, text = lib.SSL_get1_peer_certificate(self.ssl), ctypes.create_string_buffer(200)
        lib.X509_NAME_oneline(lib.X509_get_subject_name(x), text, 200)
        lib.X509_free(x)
        return text.value.decode()

    def wait(self, most):
        t, never = Time(), ctypes.c_int()
        lib.SSL_get_event_timeout(self.ssl, ctypes.byref(t), ctypes.byref(never))
        if not never.value: most = min(most, t.s + t.us / 1e6)
        select.select([self.s], [], [], most)
        lib.SSL_handle_events(self.ssl)

    def open(self, one_way=False):
        """A new stream. It gives its number."""
        end = time.monotonic() + self.timeout
        while not (s := lib.SSL_new_stream(self.ssl, 1 if one_way else 0)):
            lib.ERR_clear_error()
            self.step()
            assert time.monotonic() < end, "no more streams"
        id = lib.SSL_get_stream_id(s)
        self.streams[id] = s
        return id

    def send(self, id, data=b"", end=False):
        """Everything, once there is room."""
        data = self.waiting.pop(id, (b"", False))[0] + data
        n = ctypes.c_size_t()
        if end and not data and id in self.streams and lib.SSL_stream_conclude(self.streams[id], 0): self.said.add(id)
        while data and id in self.streams:
            lib.ERR_clear_error()
            piece = data[:65536]
            if lib.SSL_write_ex2(self.streams[id], piece, len(piece), 1 if end and len(piece) == len(data) else 0, ctypes.byref(n)):
                data = data[n.value:]
                if not data and end: self.said.add(id)
                if not data: break
            elif lib.SSL_get_error(self.streams[id], 0) != WANT_WRITE: break
            else: self.step()
        lib.SSL_handle_events(self.ssl)

    def reset(self, id, code):
        """Ends our half of it, and with it the other one: whoever frees a stream tells the other side that nobody reads."""
        self.stopped[id] = None
        lib.SSL_stream_reset(self.streams[id], ctypes.byref(Code(code, None)), 8)
        lib.SSL_handle_events(self.ssl)

    def leave(self, id):
        lib.SSL_free(self.streams.pop(id))
        lib.SSL_handle_events(self.ssl)

    def arrived(self, id, s):
        """Whether the server has all of it. Then OpenSSL 3.5.5 must not be asked how that half is doing: it reads what it has freed."""
        used = ctypes.c_uint64()
        lib.SSL_get_value_uint(s, 0, 8, ctypes.byref(used))
        return id in self.said and not used.value

    def step(self, most=0.05):
        """Takes what there is, and waits a little if that is nothing."""
        lib.SSL_handle_events(self.ssl)
        while s := lib.SSL_accept_stream(self.ssl, 1): self.streams[lib.SSL_get_stream_id(s)] = s
        any, n = False, ctypes.c_size_t()
        for id, s in list(self.streams.items()):
            if id not in self.ends and id & 3 != 2 and id not in self.unread:
                while True:
                    lib.ERR_clear_error()
                    if lib.SSL_read_ex(s, self.buffer, 65536, ctypes.byref(n)):
                        self.data.setdefault(id, bytearray()).extend(self.buffer.raw[:n.value])
                        any = True
                        continue
                    why = lib.SSL_get_error(s, 0)
                    if why == WANT_READ: break
                    code = ctypes.c_uint64()
                    if why == READ_CLOSED: self.ends[id] = "end"
                    elif lib.SSL_get_stream_read_error_code(s, ctypes.byref(code)) == 1: self.ends[id] = code.value
                    else: break  # That was the connection.
                    any = True
                    break
            # OpenSSL says that we have reset it, which it has done for us, with the code of the other side.
            if id not in self.stopped and id & 3 != 3 and not self.arrived(id, s) and lib.SSL_get_stream_write_state(s) == 4:
                code = ctypes.c_uint64()
                lib.SSL_get_stream_write_error_code(s, ctypes.byref(code))
                self.stopped[id] = code.value
        if any: return True
        if lib.SSL_get_shutdown(self.ssl): raise Gone(self.closed(), self.why)
        self.wait(most)
        return False
