"""Native checks: Python owns PTYs; the tracked Tcl fixture owns exit proof."""
import base64
import errno
import fcntl
import json
import os
import pathlib
import pty
import selectors
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time


# A nonzero fixed result identifies phase and reason without exception payloads.
# Status is 1 + reason index, plus PHASE_WIDTH per later phase.
# Keep at most PHASE_WIDTH reasons; all native proof predicates remain required.
# Only these fixed messages may leave the launcher; never print exception data.
FAILURE_REASONS = (
    'unexpected launcher failure',
    'duplicate native header',
    'duplicate quit request',
    'incomplete native handshake',
    'invalid native WebSocket upgrade',
    'invalid native handshake',
    'launcher missing Tcl library path',
    'invalid native orchestration event',
    'invalid native request ID',
    'live history crossed the exit boundary',
    'live history was not rendered before terminal restoration',
    'missing or duplicate native exit advice',
    'missing or duplicate wrapper recovery',
    'missing ordered terminal restoration sequence',
    'native authentication failed',
    'native characterization blocked unsupported request',
    'native child or terminal survived exit',
    'native exit characterization timed out',
    'native exit did not restore terminal attributes',
    'native fixture WebSocket failed',
    'native fixture listener survived cleanup',
    'native footer arrived before terminal restoration',
    'native metadata handshake was incomplete',
    'native never entered interactive mode',
    'native never entered interactive mode after rendering history',
    'native normal exit status changed',
    'native orchestration disconnected',
    'native output exposed the bearer token',
    'native reconnect or remote stop advice was incomplete or out of order',
    'native session lifecycle was incomplete',
    'native synthetic token counts changed',
    'native synthetic token summary was missing or duplicated',
    'obsolete remote advice survived wrapper exit',
    'private fixture directory required',
    'shared-server lifetime advice was missing',
    'unbounded native handshake',
    'unbounded native metadata requests',
    'unbounded native presentation',
    'unbounded native request',
    'unexpected extra native connection',
    'unrelated session requested',
    'wrapper did not disable terminal mouse mode',
    'wrapper recovery changed launcher or session arguments',
    'wrapper recovery resolved to another launcher',
    'wrapper recovery was not copyable',
    'native Codex executable is unavailable',
    'wrapper stopped the private shared-server fixture',
    'native fixture failed after its result',
    'private real-server startup failed',
    'native fixture exited without a result',
    'unbounded fixture control message',
    'native fixture wrote invalid control JSON',
    'duplicate native launch',
    'unknown fixture control action',
    'native fixture completed before child exit',
    'invalid fixture checkpoint',
    'native exit timeout awaiting native launch',
    'native exit timeout awaiting metadata handshake',
    'native exit timeout awaiting thread resume',
    'native exit timeout awaiting rendered history',
    'native exit timeout awaiting interactive terminal',
    'native exit timeout awaiting native exit',
    'native exit timeout awaiting fixture completion',
    'native initialization timeout',
    'native initialization failed',
    'native exit timeout',
    'native exit failed',
    'native initialization driver failed',
    'launcher subprocess timed out',
    'launcher OS error',
    'native check interrupted',
    'native wrapper status zero after SIGTERM',
    'native wrapper status one after SIGTERM',
    'native initialization wait record invalid',
    'native initialization signal delivery failed',
    'native post-handshake guard error with failed exit',
    'native termination timeout with wrapper gone',
    'native termination timeout with wrapper alive',
    'launcher bad file descriptor',
    'launcher broken pipe',
    'launcher executable missing',
    'launcher access denied',
    'launcher signal permission denied',
    'launcher input/output error',
)
PHASE_WIDTH = 84
assert len(FAILURE_REASONS) <= PHASE_WIDTH


def report_failure(phase, error):
    reason = str(error)
    # Keep the status bounded while identifying a missing optional environment
    # entry. Header rejection remains a failing handshake, with no predicate change.
    if reason == "invalid native header":
        reason = "invalid native handshake"
    if isinstance(error, KeyError) and error.args == ("TCLLIBPATH",):
        reason = "launcher missing Tcl library path"
    if isinstance(error, OSError):
        reason = {
            errno.EBADF: "launcher bad file descriptor",
            errno.EPIPE: "launcher broken pipe",
            errno.ENOENT: "launcher executable missing",
            errno.EACCES: "launcher access denied",
            errno.EPERM: "launcher signal permission denied",
            errno.EIO: "launcher input/output error",
        }.get(error.errno, "launcher OS error")
    if reason not in FAILURE_REASONS:
        if isinstance(error, subprocess.TimeoutExpired):
            reason = "launcher subprocess timed out"
        elif isinstance(error, OSError):
            reason = "launcher OS error"
        else:
            reason = "unexpected launcher failure"
    offset = {"unwrapped-exit": 0, "wrapped-exit": PHASE_WIDTH, "initialization": 2 * PHASE_WIDTH}
    status = offset[phase] + FAILURE_REASONS.index(reason) + 1
    print(f"Error [ERR_TEST_FAILURE]: native {phase}: {reason}; diagnostic status {status}",
          file=sys.stderr)
    failure_type = "testTimeoutFailure" if "timeout" in reason or "timed out" in reason else "testCodeFailure"
    print(f"  failureType: '{failure_type}'", file=sys.stderr)
    return status


def group_gone(process):
    try:
        os.killpg(process.pid, 0)
    except ProcessLookupError:
        return True
    return False


def stop(process):
    if process is not None:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait(timeout=2)


def interrupted(signum, frame):
    raise RuntimeError("native check interrupted")










def characterize_native_exit(env, deadline, wrapped=False):
    native = shutil.which("codex", path=env["PATH"])
    if native is None:
        raise RuntimeError("native Codex executable is unavailable")
    with tempfile.TemporaryDirectory(prefix="codex-exit-") as scratch:
        fixture_path = pathlib.Path("tests/native-exit.test.tcl").resolve()
        wrapper_path = pathlib.Path("codex-retry").resolve()
        fixture = child = None
        master = slave = None
        try:
            fixture = subprocess.Popen(
                ["tclsh", str(fixture_path), scratch] + (["wrapped"] if wrapped else []), env=env,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, start_new_session=True,
            )

            def notify(**event):
                fixture.stdin.write(json.dumps(event).encode() + b"\n")
                fixture.stdin.flush()

            def mode():
                attributes = termios.tcgetattr(master)
                return dict(restored=attributes == original_mode,
                            canonical=bool(attributes[3] & termios.ICANON))

            with selectors.DefaultSelector() as selector:
                selector.register(fixture.stdout, selectors.EVENT_READ, "fixture")
                commands = b""
                cursor_tail = b""
                output_bytes = 0
                pty_eof = exit_sent = completed = False
                awaiting = "native launch"
                expires = min(deadline, time.monotonic() + 90)
                while not completed:
                    if time.monotonic() >= expires:
                        raise RuntimeError(f"native exit timeout awaiting {awaiting}")
                    for key, _ in selector.select(0.05):
                        try:
                            data = os.read(key.fd, 16384)
                        except OSError as error:
                            if key.data != "native" or error.errno != errno.EIO:
                                raise
                            data = b""
                        if key.data == "native":
                            if not data:
                                selector.unregister(master)
                                pty_eof = True
                                continue
                            output_bytes += len(data)
                            if output_bytes > 262144:
                                raise RuntimeError("unbounded native presentation")
                            notify(event="data", data=base64.b64encode(data).decode(), **mode())
                            # Answer terminal queries without interpreting model text.
                            queries = cursor_tail + data
                            count = queries.count(b"\x1b[6n")
                            cursor_tail = queries[-3:]
                            if count:
                                os.write(master, b"\x1b[1;1R" * count)
                            continue
                        if not data:
                            raise RuntimeError("native fixture exited without a result")
                        commands += data
                        if len(commands) > 65536:
                            raise RuntimeError("unbounded fixture control message")
                        while b"\n" in commands:
                            line, commands = commands.split(b"\n", 1)
                            try:
                                command = json.loads(line)
                            except (json.JSONDecodeError, UnicodeDecodeError):
                                raise RuntimeError("native fixture wrote invalid control JSON") from None
                            action = command["action"]
                            if action == "launch":
                                if child is not None:
                                    raise RuntimeError("duplicate native launch")
                                master, slave = pty.openpty()
                                fcntl.ioctl(slave, termios.TIOCSWINSZ,
                                            struct.pack("HHHH", 36, 180, 0, 0))
                                original_mode = termios.tcgetattr(slave)
                                # No real home, saved sessions, credentials, hooks or
                                # local service configuration are made available.
                                native_env = {name: env[name] for name in
                                              ("PATH", "LD_LIBRARY_PATH", "TMPDIR", "TMP", "TEMP")
                                              if name in env}
                                native_env.update(HOME=scratch, CODEX_HOME=scratch,
                                                  XDG_CONFIG_HOME=scratch, XDG_CACHE_HOME=scratch,
                                                  XDG_STATE_HOME=scratch, LANG="C.UTF-8",
                                                  CODEX_RETRY_TOKEN=command["token"],
                                                  TERM="xterm-256color", NO_COLOR="1")
                                launch = [native, "--remote", command["endpoint"],
                                          "--remote-auth-token-env", "CODEX_RETRY_TOKEN",
                                          "--no-alt-screen", "resume", command["session"]]
                                if wrapped:
                                    shim_dir = pathlib.Path(scratch) / "bin"
                                    shim_dir.mkdir(mode=0o700)
                                    shim = shim_dir / "codex"
                                    (shim_dir / "codex-retry").symlink_to(wrapper_path)
                                    shim.write_text(
                                        '#!/bin/sh\nif [ "$1 $2 $3" = "app-server daemon start" ]; then exit 0; fi\n'
                                        'if [ "$1 $2" = "app-server proxy" ]; then\n'
                                        f'exec expect {shlex.quote(str(fixture_path))} --backend\nfi\n'
                                        f'exec {shlex.quote(native)} "$@"\n'
                                    )
                                    shim.chmod(0o700)
                                    if "TCLLIBPATH" in env:
                                        native_env["TCLLIBPATH"] = env["TCLLIBPATH"]
                                    native_env.update(
                                        PATH=str(shim_dir) + os.pathsep + env["PATH"],
                                        NATIVE_EXIT_ENDPOINT=command["endpoint"],
                                        NATIVE_EXIT_TOKEN=command["token"],
                                    )
                                    launch = [str(wrapper_path), "resume", command["session"]]
                                child = subprocess.Popen(
                                    launch,
                                    cwd=scratch, env=native_env, stdin=slave,
                                    stdout=slave, stderr=slave, start_new_session=True,
                                    preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0),
                                )
                                os.close(slave)
                                slave = None
                                selector.register(master, selectors.EVENT_READ, "native")
                                awaiting = "metadata handshake"
                            elif action == "checkpoint":
                                checkpoints = {"initialized": "thread resume", "resumed": "rendered history"}
                                if command.get("name") not in checkpoints:
                                    raise RuntimeError("invalid fixture checkpoint")
                                awaiting = checkpoints[command["name"]]
                            elif action == "snapshot":
                                awaiting = "interactive terminal"
                                notify(event="snapshot", **mode())
                            elif action == "input":
                                awaiting = "native exit"
                                payload = base64.b64decode(command["data"], validate=True)
                                os.write(master, payload)
                            elif action == "fail":
                                if command.get("message") == "native exit characterization timed out":
                                    raise RuntimeError(f"native exit timeout awaiting {awaiting}")
                                raise AssertionError(command["message"])
                            elif action == "complete":
                                if not exit_sent:
                                    raise RuntimeError("native fixture completed before child exit")
                                completed = True
                            else:
                                raise RuntimeError("unknown fixture control action")
                    if child is not None and child.poll() is not None and pty_eof and not exit_sent:
                        awaiting = "fixture completion"
                        notify(event="exited", status=child.wait(timeout=2), reaped=True,
                               groupGone=group_gone(child), ptyEof=True, **mode())
                        exit_sent = True
                fixture.stdin.close()
                if fixture.wait(timeout=2) != 0:
                    raise RuntimeError("native fixture failed after its result")
        finally:
            stop(child)
            stop(fixture)
            if fixture is not None:
                fixture.stdout.close()
                if not fixture.stdin.closed:
                    fixture.stdin.close()
            for descriptor in (master, slave):
                if descriptor is not None:
                    os.close(descriptor)
    print(f"PASS: {'wrapped' if wrapped else 'native'} combined-PTY exit boundary, live lookalikes, reconnect/stop advice, "
          "synthetic token summary, restored terminal, status and cleanup; inference blocked")


# Preserve the original guarded initialization and signal/status check.


def initialization_smoke(env, deadline):
    # A private, explicitly owned real server exercises initialize/initialized
    # through the installed stdio bridge. No user daemon/config/history is used.
    native = shutil.which("codex", path=env["PATH"])
    wrapper = str(pathlib.Path("codex-retry").resolve())
    with tempfile.TemporaryDirectory(prefix="codex-init-") as scratch:
        private_env = {name: env[name] for name in
                       ("PATH", "TCLLIBPATH", "LD_LIBRARY_PATH", "TMPDIR", "TMP", "TEMP")
                       if name in env}
        private_env.update(HOME=scratch, CODEX_HOME=scratch,
                           XDG_CONFIG_HOME=scratch, XDG_CACHE_HOME=scratch,
                           XDG_STATE_HOME=scratch, TERM="xterm-256color", LANG="C.UTF-8")
        socket_path = pathlib.Path(scratch) / "control.sock"
        server = subprocess.Popen(
            [native, "app-server", "--listen", "unix://" + str(socket_path)],
            cwd=scratch, env=private_env, stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
        )
        master, slave = pty.openpty()
        try:
            while not socket_path.exists():
                if server.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("private real-server startup failed")
                time.sleep(0.02)
            shim_dir = pathlib.Path(scratch) / "bin"
            shim_dir.mkdir(mode=0o700)
            shim = shim_dir / "codex"
            shim.write_text(
                '#!/bin/sh\nif [ "$1 $2 $3" = "app-server daemon start" ]; then exit 0; fi\n'
                'if [ "$1 $2" = "app-server proxy" ]; then shift 2;\n'
                f'exec {shlex.quote(native)} app-server proxy --sock {shlex.quote(str(socket_path))} "$@"\nfi\n'
                f'exec {shlex.quote(native)} "$@"\n'
            )
            shim.chmod(0o700)
            private_env["PATH"] = str(shim_dir) + os.pathsep + env["PATH"]
            fixture_path = pathlib.Path("tests/native-exit.test.tcl").resolve()
            exported = subprocess.run(
                ["tclsh", str(fixture_path), "--initialization-driver"],
                env=private_env, cwd=scratch, stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=max(1, min(5, deadline - time.monotonic())),
            )
            try:
                proof = exported.stdout.decode("utf-8")
            except UnicodeError:
                proof = ""
            if (exported.returncode != 0 or len(exported.stdout) > 32768 or
                    not proof.startswith("# CODEX_RETRY_NATIVE_INITIALIZATION_DRIVER_V1\n") or
                    proof.count("source codex-retry") != 1):
                print("native initialization result: code=5", file=sys.stderr, flush=True)
                raise RuntimeError("native initialization driver failed")
            driver = proof.replace("source codex-retry", "source {" + wrapper + "}")
            result = subprocess.run(
                ["expect", "-c", driver], env=private_env, cwd=scratch, stdin=slave,
                timeout=max(1, deadline - time.monotonic()), start_new_session=True,
                preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0),
            ).returncode
            if server.poll() is not None:
                raise RuntimeError("wrapper stopped the private shared-server fixture")
            if result:
                details = {
                    64: "native wrapper status zero after SIGTERM",
                    65: "native wrapper status one after SIGTERM",
                    66: "native exit failed",
                    67: "native exit failed",
                    68: "native initialization wait record invalid",
                    69: "native exit failed",
                    70: "native initialization wait record invalid",
                    71: "native initialization signal delivery failed",
                    72: "native initialization signal delivery failed",
                    73: "native initialization signal delivery failed",
                    74: "native initialization wait record invalid",
                    75: "native post-handshake guard error with failed exit",
                    76: "native termination timeout with wrapper gone",
                    77: "native termination timeout with wrapper alive",
                }
                known = {1, 2, 3, 4, 5, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77}
                safe_result = result if result in known else 5
                print(f"native initialization result: code={safe_result}", file=sys.stderr, flush=True)
                failures = {1: "native initialization timeout", 2: "native initialization failed",
                            3: "native exit timeout", 4: "native exit failed"}
                raise RuntimeError(details.get(result, failures.get(result, "native initialization driver failed")))
            return result
        finally:
            stop(server)
            os.close(master)
            os.close(slave)


def main():
    os.chdir(pathlib.Path(__file__).resolve().parent.parent)
    for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(signum, interrupted)
    env = os.environ.copy()
    env["TERM"] = "xterm-256color"
    deadline = time.monotonic() + 220
    phase = "unwrapped-exit"
    try:
        characterize_native_exit(env, deadline)
        phase = "wrapped-exit"
        characterize_native_exit(env, deadline, wrapped=True)
        phase = "initialization"
        return initialization_smoke(env, deadline)
    except Exception as error:
        return report_failure(phase, error)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        print("Error [ERR_TEST_FAILURE]: native launcher setup failed", file=sys.stderr)
        sys.exit(253)
