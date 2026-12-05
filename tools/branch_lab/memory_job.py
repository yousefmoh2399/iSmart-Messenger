"""Run a lab executable in a Windows Job with a cap on combined committed memory."""

import argparse
import ctypes as c
import json
import subprocess
from ctypes import wintypes as w


class BasicLimits(c.Structure):
    _fields_ = [
        ("per_process_time", c.c_int64), ("per_job_time", c.c_int64),
        ("flags", w.DWORD), ("min_working_set", c.c_size_t),
        ("max_working_set", c.c_size_t), ("active_processes", w.DWORD),
        ("affinity", c.c_size_t), ("priority_class", w.DWORD),
        ("scheduling_class", w.DWORD),
    ]


class ExtendedLimits(c.Structure):
    _fields_ = [
        ("basic", BasicLimits), ("io", c.c_uint64 * 6),
        ("process_memory", c.c_size_t), ("job_memory", c.c_size_t),
        ("peak_process_memory", c.c_size_t), ("peak_job_memory", c.c_size_t),
    ]


class Startup(c.Structure):
    _fields_ = [
        ("cb", w.DWORD), ("reserved", w.LPWSTR), ("desktop", w.LPWSTR),
        ("title", w.LPWSTR), ("x", w.DWORD), ("y", w.DWORD),
        ("x_size", w.DWORD), ("y_size", w.DWORD), ("x_chars", w.DWORD),
        ("y_chars", w.DWORD), ("fill", w.DWORD), ("flags", w.DWORD),
        ("show", w.WORD), ("reserved_bytes", w.WORD),
        ("reserved_pointer", w.LPVOID), ("stdin", w.HANDLE),
        ("stdout", w.HANDLE), ("stderr", w.HANDLE),
    ]


class ProcessInfo(c.Structure):
    _fields_ = [
        ("process", w.HANDLE), ("thread", w.HANDLE),
        ("pid", w.DWORD), ("thread_id", w.DWORD),
    ]


api = c.WinDLL("kernel32", use_last_error=True)


def function(name, result, *args):
    fn = getattr(api, name)
    fn.restype, fn.argtypes = result, args
    return fn


def check(value):
    if not value:
        raise c.WinError(c.get_last_error())


def run(options):
    create_job = function("CreateJobObjectW", w.HANDLE, w.LPVOID, w.LPCWSTR)
    set_limits = function("SetInformationJobObject", w.BOOL, w.HANDLE, c.c_int, w.LPVOID, w.DWORD)
    query = function("QueryInformationJobObject", w.BOOL, w.HANDLE, c.c_int, w.LPVOID, w.DWORD, w.LPVOID)
    create = function(
        "CreateProcessW", w.BOOL, w.LPCWSTR, w.LPWSTR, w.LPVOID, w.LPVOID,
        w.BOOL, w.DWORD, w.LPVOID, w.LPCWSTR, c.POINTER(Startup), c.POINTER(ProcessInfo),
    )
    assign = function("AssignProcessToJobObject", w.BOOL, w.HANDLE, w.HANDLE)
    resume = function("ResumeThread", w.DWORD, w.HANDLE)
    wait = function("WaitForSingleObject", w.DWORD, w.HANDLE, w.DWORD)
    exit_code = function("GetExitCodeProcess", w.BOOL, w.HANDLE, c.POINTER(w.DWORD))
    terminate = function("TerminateProcess", w.BOOL, w.HANDLE, w.UINT)
    close = function("CloseHandle", w.BOOL, w.HANDLE)

    job = create_job(None, None)
    check(job)
    process = ProcessInfo()
    assigned = False
    try:
        limits = ExtendedLimits()
        limits.basic.flags = 0x200 | 0x2000
        limits.job_memory = options.memory_mib * 1024 * 1024
        info_class = 9
        check(set_limits(job, info_class, c.byref(limits), c.sizeof(limits)))
        startup = Startup(cb=c.sizeof(Startup), flags=1, show=int(options.interactive))
        command = c.create_unicode_buffer(subprocess.list2cmdline(options.command))
        check(create(None, command, None, None, False, 4, None, None, c.byref(startup), c.byref(process)))
        check(assign(job, process.process))
        assigned = True
        if resume(process.thread) == 0xFFFFFFFF:
            raise c.WinError(c.get_last_error())
        timeout = wait(process.process, options.seconds * 1000) != 0
        code = w.DWORD()
        check(exit_code(process.process, c.byref(code)))
        check(query(job, info_class, c.byref(limits), c.sizeof(limits), None))
        print(json.dumps({
            "memoryLimitMiB": options.memory_mib,
            "peakCommitMiB": round(limits.peak_job_memory / 1024**2, 1),
            "timedOut": timeout,
            "exitCode": None if timeout else code.value,
        }), flush=True)
        return 1 if timeout or code.value else 0
    finally:
        if process.process:
            if not assigned:
                terminate(process.process, 1)
            close(process.process)
            close(process.thread)
        close(job)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--memory-mib", type=int, default=512)
    parser.add_argument("--seconds", type=int, default=60)
    parser.add_argument("--interactive", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.command[:1] == ["--"]:
        args.command.pop(0)
    if not args.command or args.memory_mib <= 0 or args.seconds <= 0:
        parser.error("Provide an executable, positive memory cap, and positive timeout")
    raise SystemExit(run(args))
